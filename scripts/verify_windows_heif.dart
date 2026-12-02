import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fqapp/services/wic_heif_decoder.dart';
import 'package:fqapp/widgets/reader/heif_illustration_provider.dart';

/// Standalone Windows HEIF bridge check.
///
/// ```
/// flutter run -d windows -t scripts/verify_windows_heif.dart -- "<dir>"
/// ```
///
/// For every `.heic` in the directory this checks three things: the real
/// `fqapp/heic_images` channel produces a PNG, [HeifIllustrationProvider]
/// renders a first frame through it, and the same provider renders again from
/// bytes supplied locally (the cache-hit path, which must not need the
/// channel).
///
/// Nothing else on the machine is read — no library, cache or reading progress.
/// A report is written to `<dir>/heif-check.txt` and the process exits non-zero
/// when any check fails.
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
    if (!looksLikeHeif(bytes)) {
      log('$name bytes=${bytes.length} FAIL(not HEIF)');
      failures++;
      continue;
    }

    try {
      final png = await WicHeifDecoder.decodePng(bytes);
      final frame = await _decodePng(png);
      log(
        '$name channel bytes=${bytes.length} png=${png.length} '
        'size=${frame.width}x${frame.height} ok',
      );
      frame.dispose();
    } catch (error) {
      log('$name channel FAIL $error');
      failures++;
      continue;
    }

    // The production provider choosing the channel by URL.
    final bridged = await _rendersFirstFrame(
      HeifIllustrationProvider(file.uri.toString()),
    );
    log('$name widget-bridge first-frame=$bridged ${bridged ? "ok" : "FAIL"}');
    if (!bridged) failures++;

    // The cache-hit path: bytes already on disk, no channel involved.
    final cached = await _rendersFirstFrame(
      HeifIllustrationProvider(
        'https://example.test/cached.heic',
        loader: (_) async => bytes,
        decoder: (data, width, height) =>
            WicHeifDecoder.decodePng(data, maxWidth: width, maxHeight: height),
      ),
    );
    log('$name widget-cached first-frame=$cached ${cached ? "ok" : "FAIL"}');
    if (!cached) failures++;
  }

  log('RESULT: ${failures == 0 ? "PASS" : "FAIL"} ($failures failure(s))');
  await File('${directory.path}/heif-check.txt')
      .writeAsString(lines.join('\n'), flush: true);
  exit(failures == 0 ? 0 : 1);
}

/// Resolves [provider] against the real engine and reports whether a first
/// frame arrived. This exercises the same decode and stream machinery the
/// reader uses, without mounting a widget tree.
Future<bool> _rendersFirstFrame(ImageProvider<Object> provider) async {
  final stream = provider.resolve(ImageConfiguration.empty);
  final result = Completer<bool>();
  late ImageStreamListener listener;
  listener = ImageStreamListener(
    (info, _) {
      if (!result.isCompleted) result.complete(true);
      info.dispose();
    },
    onError: (Object error, StackTrace? stack) {
      // ignore: avoid_print
      print('HEIF-CHECK render error: $error');
      if (!result.isCompleted) result.complete(false);
    },
  );
  stream.addListener(listener);
  final ok = await result.future.timeout(
    const Duration(seconds: 20),
    onTimeout: () => false,
  );
  stream.removeListener(listener);
  return ok;
}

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
