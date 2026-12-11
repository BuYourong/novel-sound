import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/app_theme.dart';
import 'package:fqapp/services/app_theme_style.dart';
import 'package:fqapp/services/legado_theme_importer.dart';
import 'package:fqapp/services/theme_package.dart';
import 'package:fqapp/services/theme_package_files.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

Uint8List _samplePng({int r = 40, int g = 120, int b = 90}) {
  final image = img.Image(width: 16, height: 16);
  img.fill(image, color: img.ColorRgb8(r, g, b));
  return Uint8List.fromList(img.encodePng(image));
}

Uint8List _buildZip(Map<String, List<int>> files) {
  final archive = Archive();
  for (final entry in files.entries) {
    archive.addFile(ArchiveFile(entry.key, entry.value.length, entry.value));
  }
  return Uint8List.fromList(ZipEncoder().encode(archive));
}

void main() {
  late Directory tempDir;
  late ThemePackageFiles files;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('legado-theme-test-');
    files = ThemePackageFiles(supportDirectory: () async => tempDir);
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test(
    'imports legado_NG manifest.json with seed, pureBlack, manual override and background',
    () async {
      final manifest = {
        'formatVersion': 1,
        'name': '夜幕松风',
        'resources': {'bgImageLight': 'assets/day.png'},
        'coverAlbums': [
          {'name': '默认图集'},
        ],
        'config': {
          'paletteStyle': 'vibrant',
          'customContrast': 'High',
          'isPureBlack': true,
          'cPrimary': 0xFF2E7D32,
          'cNPrimary': 0xFF1565C0,
          // Manual day accent overrides seed; 0 must fall back to seed, NOT transparent black.
          'themeColor': 0xFFD84315,
          'themeBackgroundColor': 0,
          'primaryTextColor': 0,
          'overrideBaseCardCornerRadius': true,
          'baseCardCornerRadius': 20.0,
          'bgImageLightBlur': 6,
          'bottomBarOpacity': 80,
          'transparentNavBar': true,
          'enableBlur': true,
          'navIconHome': 'icons/home.png',
          'largeContainerBackgroundImageLight': 'assets/container.png',
          'composeEngine': 'miuix',
          'appFontPath': 'fonts/custom.ttf',
          'customFutureFlag': 'keep-me',
        },
      };
      final zip = _buildZip({
        'manifest.json': utf8.encode(jsonEncode(manifest)),
        'assets/day.png': _samplePng(r: 220, g: 235, b: 225),
        'fonts/custom.ttf': [1, 2, 3, 4],
      });

      final outcome = await files.decodePackageWithReport(zip);
      final pkg = outcome.package;
      expect(outcome.sourceFormat, 'legado-ng-portable-v1');
      expect(pkg.name, '夜幕松风 副本');
      expect(pkg.light.accent, const Color(0xFFD84315));
      // 0 fell back to seed-generated light background (opaque, not 0x00000000).
      expect((pkg.light.background.toARGB32() >> 24) & 0xFF, 0xFF);
      expect(pkg.light.background, isNot(const Color(0x00000000)));
      // Pure black dark mode applied.
      expect(pkg.dark.background, const Color(0xFF000000));
      expect(pkg.dark.card, const Color(0xFF121212));
      expect(pkg.radius, 20.0);

      final presentation = pkg.presentation(Brightness.light);
      expect(presentation.dayBackground.path, isNotNull);
      expect(File(presentation.dayBackground.path!).existsSync(), isTrue);
      expect(presentation.dayBackground.blur, 6.0);
      expect(presentation.dock.floating, isTrue);
      expect(presentation.dock.opacity, closeTo(0.8, 0.01));

      // Ignored categories reported accurately.
      expect(
        outcome.ignoredCategories,
        containsAll([
          '封面图集',
          '自定义导航图标图片',
          '容器独立背景',
          '抽屉与毛玻璃参数',
          '特效脚本与专有渲染器',
          '自定义字体文件',
        ]),
      );
      // Unknown key summary retained safely.
      final meta = pkg.extensions['legado_import'] as Map;
      expect(meta['unknownKeys'], contains('customFutureFlag'));
    },
  );

  test('imports legacy application_theme.json format', () async {
    final legacy = {
      'themeName': '旧版极光',
      'cPrimary': 0xFF6A1B9A,
      'themeColorNight': 0xFFCE93D8,
      'isPureBlack': false,
    };
    final zip = _buildZip({
      'application_theme.json': utf8.encode(jsonEncode(legacy)),
    });

    final outcome = await files.decodePackageWithReport(zip);
    expect(outcome.sourceFormat, 'legado-md3-legacy-v1');
    expect(outcome.package.name, '旧版极光 副本');
    expect(outcome.package.dark.accent, const Color(0xFFCE93D8));
  });

  test(
    'imports rimvoid/legado single-side theme.json and completes missing side from baseStyle',
    () async {
      final rimvoid = {
        'name': '墨韵夜读',
        'dirName': 'moyun',
        'isNightTheme': true,
        'updatedAt': 1700000000000,
        'config': {
          'themeName': '墨韵夜读',
          'isNightTheme': true,
          'primaryColor': '#37474F',
          'accentColor': '#FF8A65',
          'backgroundColor': '#181A1B',
          'bottomBackground': '#242729',
          'uiFontColor': '#ECEFF1',
          'backgroundImgPath': 'background.png',
          'backgroundImgBlur': 8,
          'transparentNavBar': true,
          'bookInfoBackgroundImgPath': 'book_info_background.png',
        },
      };
      final zip = _buildZip({
        'theme.json': utf8.encode(jsonEncode(rimvoid)),
        'background.png': _samplePng(r: 20, g: 24, b: 32),
      });

      final outcome = await files.decodePackageWithReport(
        zip,
        fallbackBaseStyle: AppThemeStyle.study,
      );
      final pkg = outcome.package;
      expect(outcome.sourceFormat, 'rimvoid-legado-v1');
      expect(pkg.baseStyle, AppThemeStyle.study);
      // Night side mapped from theme.json
      expect(pkg.dark.accent, const Color(0xFFFF8A65));
      expect(pkg.dark.background, const Color(0xFF181A1B));
      expect(pkg.dark.card, const Color(0xFF242729));
      expect(pkg.dark.text, const Color(0xFFECEFF1));
      // Day side completed from study base theme
      final studyLight = ThemeColors.fromTheme(
        AppTheme.createTheme(Brightness.light, style: AppThemeStyle.study),
      );
      expect(pkg.light.background, studyLight.background);
      expect(pkg.light.accent, studyLight.accent);
      // Night background persisted
      final presentation = pkg.presentation(Brightness.dark);
      expect(presentation.nightBackground.path, isNotNull);
      expect(presentation.nightBackground.blur, 8.0);
      expect(outcome.ignoredCategories, contains('容器独立背景'));
    },
  );

  test(
    'rejects ZIP path traversal, absolute path, and case-insensitive duplicate',
    () async {
      final traversalZip = _buildZip({'../evil.json': utf8.encode('{}')});
      expect(
        () => LegadoThemeImporter.parseZip(traversalZip),
        throwsA(isA<FormatException>()),
      );

      final absZip = _buildZip({'/etc/passwd': utf8.encode('root')});
      expect(
        () => LegadoThemeImporter.parseZip(absZip),
        throwsA(isA<FormatException>()),
      );

      final dupZip = _buildZip({
        'theme.json': utf8.encode('{}'),
        'BG.PNG': [1, 2, 3],
        'bg.png': [4, 5, 6],
      });
      expect(
        () => LegadoThemeImporter.parseZip(dupZip),
        throwsA(isA<FormatException>()),
      );
    },
  );

  test(
    'rejects ZIP bombs (too many entries or excessive compression ratio)',
    () async {
      final many = <String, List<int>>{
        for (var i = 0; i < LegadoThemeImporter.maxEntries + 1; i++)
          'f$i.txt': [1],
      };
      expect(
        () => LegadoThemeImporter.parseZip(_buildZip(many)),
        throwsA(isA<FormatException>()),
      );

      // 2 MB of zeros compresses to ~2 KB -> ratio ~1000:1 > 100:1
      final bomb = _buildZip({
        'theme.json': utf8.encode(
          '{"name":"bomb","isNightTheme":false,"config":{}}',
        ),
        'bomb.bin': List<int>.filled(2 * 1024 * 1024, 0),
      });
      expect(
        () => LegadoThemeImporter.parseZip(bomb),
        throwsA(isA<FormatException>()),
      );
    },
  );

  test(
    'rejects malformed manifest, unsupported version, dual manifest, and rolls back on corrupt image',
    () async {
      final badJson = _buildZip({'manifest.json': utf8.encode('{bad')});
      expect(
        () => files.decodePackageWithReport(badJson),
        throwsA(isA<FormatException>()),
      );

      final badVer = _buildZip({
        'manifest.json': utf8.encode(
          jsonEncode({'formatVersion': 99, 'config': {}}),
        ),
      });
      expect(
        () => files.decodePackageWithReport(badVer),
        throwsA(isA<FormatException>()),
      );

      final dual = _buildZip({
        'manifest.json': utf8.encode(
          jsonEncode({'formatVersion': 1, 'config': {}}),
        ),
        'theme.json': utf8.encode(jsonEncode({'name': 'x', 'config': {}})),
      });
      expect(
        () => files.decodePackageWithReport(dual),
        throwsA(isA<FormatException>()),
      );

      // Valid day image + corrupt night image -> must throw and leave 0 files on disk.
      final corruptImgZip = _buildZip({
        'manifest.json': utf8.encode(
          jsonEncode({
            'formatVersion': 1,
            'name': '损坏图测试',
            'resources': {
              'bgImageLight': 'day.png',
              'bgImageDark': 'night.png',
            },
            'config': {'cPrimary': 0xFF336699},
          }),
        ),
        'day.png': _samplePng(),
        'night.png': utf8.encode('not-a-real-image'),
      });
      await expectLater(
        () => files.decodePackageWithReport(corruptImgZip),
        throwsA(isA<FormatException>()),
      );
      final bgDir = Directory(
        '${tempDir.path}${Platform.pathSeparator}theme-backgrounds',
      );
      if (await bgDir.exists()) {
        expect(await bgDir.list().toList(), isEmpty);
      }
    },
  );

  test(
    'seed color generates full MD3 hierarchy, pureBlack dark, and respects manual override',
    () {
      final light = ThemeColors.fromSeed(
        seed: const Color(0xFF3A7D5C),
        brightness: Brightness.light,
        variant: DynamicSchemeVariant.vibrant,
        contrastLevel: 0.5,
      );
      final darkOled = ThemeColors.fromSeed(
        seed: const Color(0xFF3A7D5C),
        brightness: Brightness.dark,
        variant: DynamicSchemeVariant.vibrant,
        contrastLevel: 0.5,
        pureBlack: true,
      );

      expect(light.secondary, isNotNull);
      expect(light.tertiary, isNotNull);
      expect(light.primaryContainer, isNotNull);
      expect(light.surfaceContainerLow, isNotNull);
      expect(light.surfaceContainerHigh, isNotNull);
      expect(light.surfaceContainerHighest, isNotNull);
      expect(
        light.surfaceContainerHigh,
        isNot(equals(light.surfaceContainerLow)),
      );

      expect(darkOled.background, const Color(0xFF000000));
      expect(darkOled.surfaceContainerLowest, const Color(0xFF000000));
      expect(darkOled.card, isNot(equals(const Color(0xFF000000))));
      expect(darkOled.surfaceContainerHigh, isNot(equals(darkOled.card)));

      // Manual override takes priority over seed-generated color.
      const manualAccent = Color(0xFFAA2244);
      final overridden = light.withManualOverride(accent: manualAccent);
      expect(overridden.accent, manualAccent);
      expect(overridden.secondary, light.secondary);
      expect(overridden.tertiary, light.tertiary);
    },
  );

  test(
    'legacy 5-color ThemeColors JSON auto-fills MD3 roles without losing existing colors',
    () {
      final legacyJson = <String, dynamic>{
        'accent': 0xFF356952,
        'background': 0xFFEEF3ED,
        'card': 0xFFFAFCF8,
        'text': 0xFF20372B,
        'muted': 0xFF526A5B,
      };
      final parsed = ThemeColors.fromJson(legacyJson)!;
      expect(parsed.accent, const Color(0xFF356952));
      expect(parsed.background, const Color(0xFFEEF3ED));
      expect(parsed.card, const Color(0xFFFAFCF8));
      expect(parsed.text, const Color(0xFF20372B));
      expect(parsed.muted, const Color(0xFF526A5B));

      // Extended MD3 roles are auto-derived and distinct for nested surfaces.
      expect(parsed.resolvedSecondary, isNot(equals(parsed.accent)));
      expect(parsed.resolvedTertiary, isNot(equals(parsed.accent)));
      expect(
        parsed.resolvedSurfaceContainerHigh,
        isNot(equals(parsed.resolvedSurfaceContainer)),
      );
      expect(
        parsed.resolvedSurfaceContainerHighest,
        isNot(equals(parsed.resolvedSurfaceContainerHigh)),
      );
    },
  );

  test(
    'legado_NG portable ZIP export round-trips colors, seed, metadata, dock and backgrounds',
    () async {
      final bgDir = Directory(
        '${tempDir.path}${Platform.pathSeparator}theme-backgrounds',
      );
      await bgDir.create(recursive: true);
      final dayFile = File(
        '${bgDir.path}${Platform.pathSeparator}theme-0123456789abcdef0123456789abcdef.png',
      );
      await dayFile.writeAsBytes(_samplePng());

      const seedSpec = ThemeSeedSpec(
        enabled: true,
        seedColor: Color(0xFF4A6FA5),
        paletteStyle: 'expressive',
        contrastLevel: 0.5,
        pureBlack: true,
      );
      final light = ThemeColors.fromSeed(
        seed: seedSpec.seedColor!,
        brightness: Brightness.light,
        variant: seedSpec.variant,
        contrastLevel: seedSpec.contrastLevel,
      ).withManualOverride(accent: const Color(0xFFCC3355));
      final dark = ThemeColors.fromSeed(
        seed: seedSpec.seedColor!,
        brightness: Brightness.dark,
        variant: seedSpec.variant,
        contrastLevel: seedSpec.contrastLevel,
        pureBlack: seedSpec.pureBlack,
      );
      final presentation = ThemePresentation(
        dayBackground: ThemeBackgroundSpec(path: dayFile.path, blur: 10),
        dock: const ThemeDockSpec(floating: true, opacity: 0.8),
      );
      final original =
          ThemePackage(
                id: 'custom.roundtrip',
                name: '往返测试主题',
                baseStyle: AppThemeStyle.classic,
                light: light,
                dark: dark,
                radius: 18,
                extensions: presentation.mergeExtensions({}),
              )
              .withSeed(seedSpec)
              .withMetadata(
                const ThemeMetadata(
                  author: '测试作者',
                  version: '1.2.0',
                  description: '支持 legado_NG 往返导入导出',
                ),
              );

      // 1. Native JSON format preserves metadata & MD3 roles.
      final nativeBytes = await files.encodePackage(original);
      final nativeRestored = await files.decodePackage(nativeBytes);
      expect(nativeRestored.metadata.author, '测试作者');
      expect(nativeRestored.metadata.version, '1.2.0');
      expect(nativeRestored.metadata.description, '支持 legado_NG 往返导入导出');
      expect(nativeRestored.light.accent, const Color(0xFFCC3355));
      expect(nativeRestored.dark.background, const Color(0xFF000000));

      // 2. legado_NG manifest.json ZIP format round-trips with zero ignored categories.
      final zipBytes = await files.encodeLegadoZip(original);
      expect(LegadoThemeImporter.looksLikeZip(zipBytes), isTrue);

      final outcome = await files.decodePackageWithReport(zipBytes);
      expect(outcome.sourceFormat, 'legado-ng-portable-v1');
      expect(outcome.ignoredCategories, isEmpty);

      final imported = outcome.package;
      expect(imported.light.accent, original.light.accent);
      expect(imported.light.background, original.light.background);
      expect(imported.light.card, original.light.card);
      expect(imported.light.text, original.light.text);
      expect(imported.light.muted, original.light.muted);
      expect(imported.dark.background, const Color(0xFF000000));
      expect(imported.radius, 18);
      expect(imported.metadata.author, '测试作者');
      expect(imported.metadata.version, '1.2.0');
      expect(imported.metadata.description, '支持 legado_NG 往返导入导出');
      expect(imported.seed.enabled, isTrue);
      expect(imported.seed.paletteStyle, 'expressive');
      expect(imported.seed.pureBlack, isTrue);

      final importedPres = imported.presentation(Brightness.light);
      expect(importedPres.dayBackground.path, isNotNull);
      expect(importedPres.dayBackground.blur, 10);
      expect(importedPres.dock.floating, isTrue);
      expect(importedPres.dock.opacity, closeTo(0.8, 0.01));
    },
  );
}
