import 'dart:async';
import 'dart:io' show Platform;
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import '../../services/poster_cache.dart';
import '../../services/wic_heif_decoder.dart';

/// Reads the illustration bytes for [url], preferring the valid cached file and
/// falling back to a stale one when the network is unavailable.
typedef HeifBytesLoader = Future<Uint8List> Function(String url);

/// Turns HEIF bytes into PNG. Production uses the Windows bridge; tests inject
/// their own.
typedef HeifPngDecoder = Future<Uint8List> Function(
  Uint8List bytes,
  int width,
  int height,
);

/// True when this build should route [url] through the HEIF bridge: Windows,
/// and the CDN named the illustration `.heic`/`.heif`.
///
/// Every other image — including HEIC on Android, where the platform decoder
/// handles it — keeps using [CachedNetworkImageProvider] unchanged.
bool shouldUseHeifBridge(String url) => Platform.isWindows && isHeifUrl(url);

/// The production loader: the same [PosterCache] store, cache key and
/// stale-cache fallback [CachedNetworkImageProvider] uses.
Future<Uint8List> loadCachedIllustrationBytes(String url) async {
  final cache = PosterCache.instance;
  try {
    final file = await cache.getSingleFile(url);
    return await file.readAsBytes();
  } catch (error) {
    // Offline: a cached copy past its `validTill` is still better than nothing,
    // which is exactly what the normal provider does through its stream.
    final stale = await cache.getFileFromCache(url);
    if (stale != null) return stale.file.readAsBytes();
    throw ReaderImageFailure('$error');
  }
}

/// Network illustration provider for HEIC payloads Flutter cannot decode.
///
/// Used only for the Windows chapter-illustration path that
/// [shouldUseHeifBridge] selects. It keeps the ordinary behaviour of
/// [CachedNetworkImageProvider] — the same [PosterCache] store, cache keys,
/// stale-cache replay and decode caps — and only swaps the final decode step:
/// HEVC HEIF bytes go through the bridge, anything else to the engine.
@immutable
class HeifIllustrationProvider extends ImageProvider<HeifIllustrationProvider> {
  const HeifIllustrationProvider(
    this.url, {
    this.scale = 1.0,
    this.maxWidth,
    this.maxHeight,
    this.loader,
    this.decoder,
  });

  final String url;
  final double scale;
  final int? maxWidth;
  final int? maxHeight;

  /// Test seam; production reads through [loadCachedIllustrationBytes].
  final HeifBytesLoader? loader;

  /// Test seam; production uses the Windows WIC bridge.
  final HeifPngDecoder? decoder;

  @override
  Future<HeifIllustrationProvider> obtainKey(
    ImageConfiguration configuration,
  ) => SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(
    HeifIllustrationProvider key,
    ImageDecoderCallback decode,
  ) => MultiFrameImageStreamCompleter(
    codec: _loadCodec(key, decode),
    scale: key.scale,
    debugLabel: key.url,
    informationCollector: () => [
      DiagnosticsProperty<String>('Image provider', key.url),
    ],
  );

  Future<ui.Codec> _loadCodec(
    HeifIllustrationProvider key,
    ImageDecoderCallback decode,
  ) async {
    final bytes = await (key.loader ?? loadCachedIllustrationBytes)(key.url);

    if (!looksLikeHeif(bytes)) {
      // A `.heic` name is not a promise: the CDN can answer with JPEG. Hand
      // those bytes to the engine exactly as the normal provider would.
      return _decodeWithEngine(bytes, decode, key);
    }

    final width = key.maxWidth ?? 2048;
    final height = key.maxHeight ?? 4096;
    final png = key.decoder != null
        ? await key.decoder!(bytes, width, height)
        : await WicHeifDecoder.decodePng(
            bytes,
            maxWidth: width,
            maxHeight: height,
          );
    return _decodeWithEngine(png, decode, key);
  }

  /// The engine's own decoder, with the same resize caps the reader uses.
  ///
  /// [decode] takes ownership of the buffer and disposes it, so this must not.
  Future<ui.Codec> _decodeWithEngine(
    Uint8List bytes,
    ImageDecoderCallback decode,
    HeifIllustrationProvider key,
  ) async {
    final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    final targetWidth = key.maxWidth;
    final targetHeight = key.maxHeight;
    if (targetWidth == null || targetHeight == null) {
      return decode(buffer);
    }
    return decode(buffer, getTargetSize: key._fitTo(targetWidth, targetHeight));
  }

  /// Mirrors ResizeImage: scale the intrinsic size down until it fits the caps,
  /// never up, so small illustrations are not upscaled.
  ui.TargetImageSize Function(int, int) _fitTo(int maxWidth, int maxHeight) =>
      (int intrinsicWidth, int intrinsicHeight) {
        if (intrinsicWidth <= 0 || intrinsicHeight <= 0) {
          return ui.TargetImageSize(width: maxWidth, height: maxHeight);
        }
        final scale = math.min(
          maxWidth / intrinsicWidth,
          maxHeight / intrinsicHeight,
        );
        if (scale >= 1) {
          return ui.TargetImageSize(
            width: intrinsicWidth,
            height: intrinsicHeight,
          );
        }
        return ui.TargetImageSize(
          width: math.max(1, (intrinsicWidth * scale).round()),
          height: math.max(1, (intrinsicHeight * scale).round()),
        );
      };

  @override
  bool operator ==(Object other) =>
      other is HeifIllustrationProvider &&
      other.url == url &&
      other.scale == scale &&
      other.maxWidth == maxWidth &&
      other.maxHeight == maxHeight;

  @override
  int get hashCode => Object.hash(url, scale, maxWidth, maxHeight);
}
