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
}
