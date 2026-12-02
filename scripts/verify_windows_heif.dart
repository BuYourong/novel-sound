import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import 'package:fqapp/services/wic_heif_decoder.dart';

/// Standalone Windows HEIF bridge check.
///
/// Build and run against a directory of `.heic` files:
///
/// ```
/// flutter run -d windows -t scripts/verify_windows_heif.dart -- "<dir>"
/// ```
///
/// Every `.heic` in the directory goes through the real `fqapp/heic_images`
/// channel; the resulting PNG is decoded again by the engine, which is exactly
/// what the reader does. Nothing else on the machine is read: no library,
/// cache or reading progress.
///
/// A report is written to `<dir>/heif-check.txt` and the process exits non-zero
/// when any file fails.
Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  final source = args.isNotEmpty ? args.first : '';
  final lines = <String>[];

  void log(String line) {
    lines.add(line);
    // ignore: avoid_print
    print('HEIF-CHECK $line');
  }

  log(
    'platform=${Platform.operatingSystem} bridge=${WicHeifDecoder.isSupported}',
  );

  final directory = Directory(source);
  if (source.isEmpty || !await directory.exists()) {
    log('RESULT: FAIL missing directory "$source"');
    exit(1);
  }

  final files = <File>[];
  await for (final entity in directory.list()) {
    if (entity is File && entity.path.toLowerCase().endsWith('.heic')) {
      files.add(entity);
    }
  }
  files.sort((a, b) => a.path.compareTo(b.path));
  if (files.isEmpty) {
    log('RESULT: FAIL no .heic files in ${directory.path}');
    exit(1);
  }

  var failures = 0;
  for (final file in files) {
    final name = file.uri.pathSegments.last;
    final Uint8List bytes = await file.readAsBytes();
    final heif = looksLikeHeif(bytes);
    if (!heif) {
      log('$name bytes=${bytes.length} heif=false FAIL(not HEIF)');
      failures++;
      continue;
    }
    try {
      final png = await WicHeifDecoder.decodePng(bytes);
      final frame = await _decodePng(png);
      log(
        '$name bytes=${bytes.length} heif=true png=${png.length} '
        'size=${frame.width}x${frame.height} ok',
      );
      frame.dispose();
    } catch (error) {
      log('$name bytes=${bytes.length} FAIL $error');
      failures++;
    }
  }

  log('RESULT: ${failures == 0 ? "PASS" : "FAIL"} ($failures failure(s))');
  await File('${directory.path}/heif-check.txt')
      .writeAsString(lines.join('\n'), flush: true);
  exit(failures == 0 ? 0 : 1);
}

/// Decodes the bridge's PNG output through the engine, the same step the
/// reader performs, and returns the first frame.
Future<ui.Image> _decodePng(Uint8List png) async {
  final buffer = await ui.ImmutableBuffer.fromUint8List(png);
  final descriptor = await ui.ImageDescriptor.encoded(buffer);
  try {
    final codec = await descriptor.instantiateCodec();
    final frame = await codec.getNextFrame();
    codec.dispose();
    return frame.image;
  } finally {
    descriptor.dispose();
  }
}
