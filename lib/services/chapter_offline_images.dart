import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:hive_ce/hive.dart';

/// The downloaded bytes live outside the evictable poster cache. A lazy box
/// keeps them on disk until their chapter illustration actually needs them.
class ChapterOfflineImages {
  ChapterOfflineImages(this._hive);

  static const _name = 'chapter_offline_images_v1';
  static const maxImageBytes = 16 * 1024 * 1024;
  static const defaultMaxTotalBytes = 512 * 1024 * 1024;
  final HiveInterface _hive;
  Future<LazyBox<Uint8List>>? _opening;

  static String _digest(String value) =>
      sha256.convert(utf8.encode(value)).toString();

  static String _key(String bookId, String chapterId, String url) {
    var identity = url;
    try {
      final uri = Uri.parse(url);
      // A refreshed chapter may have a new signed URL for the same image.
      // Keep other query parameters because they can name a different image.
      final params = Map<String, List<String>>.of(uri.queryParametersAll)
        ..remove('x-expires')
        ..remove('x-signature');
      identity = uri
          .removeFragment()
          .replace(queryParameters: params)
          .toString();
    } on FormatException {
      // Exact matching still works for a legacy URL that cannot be normalized.
    }
    return '${_digest(bookId)}:${_digest(jsonEncode([chapterId, identity]))}';
  }

  Future<LazyBox<Uint8List>?> _box({bool create = false}) async {
    if (!create && _opening == null && !await _hive.boxExists(_name)) {
      return null;
    }
    try {
      final box = await (_opening ??= _hive.openLazyBox<Uint8List>(_name));
      if (box.isOpen) return box;
      _opening = null;
      return await _box(create: create);
    } catch (_) {
      _opening = null;
      rethrow;
    }
  }

  Future<Uint8List?> read(String bookId, String chapterId, String url) async {
    final box = await _box();
    return box?.get(_key(bookId, chapterId, url));
  }

  Future<bool> containsAll(
    String bookId,
    String chapterId,
    Iterable<String> urls,
  ) async {
    final box = await _box();
    return box != null &&
        urls.every((url) => box.containsKey(_key(bookId, chapterId, url)));
  }

  /// Stores [bytes] and returns the net byte-size delta against any replaced
  /// entry for the same normalized key.
  Future<int> write(
    String bookId,
    String chapterId,
    String url,
    Uint8List bytes,
  ) async {
    if (bytes.isEmpty || bytes.length > maxImageBytes) {
      throw const FormatException('图片大小不适合离线保存');
    }
    final box = (await _box(create: true))!;
    final key = _key(bookId, chapterId, url);
    final previous = box.containsKey(key)
        ? (await box.get(key))?.length ?? 0
        : 0;
    await box.put(key, bytes);
    return bytes.length - previous;
  }

  /// Removes one stored offline illustration and returns the removed byte size
  /// (0 when absent).
  Future<int> remove(String bookId, String chapterId, String url) async {
    final box = await _box();
    if (box == null) return 0;
    final key = _key(bookId, chapterId, url);
    if (!box.containsKey(key)) return 0;
    final removed = (await box.get(key))?.length ?? 0;
    await box.delete(key);
    return removed;
  }

  /// Sums stored offline illustration bytes for [bookId]. Used only by
  /// aggregate reconciliation scans, not hot list queries.
  Future<int> byteCountForBook(String bookId) async {
    final box = await _box();
    if (box == null) return 0;
    final prefix = '${_digest(bookId)}:';
    var total = 0;
    for (final key in box.keys) {
      if (key is! String || !key.startsWith(prefix)) continue;
      total += (await box.get(key))?.length ?? 0;
    }
    return total;
  }

  Future<void> clear({String? bookId}) async {
    final box = await _box();
    if (box == null) return;
    if (bookId == null) {
      await box.clear();
    } else {
      final prefix = '${_digest(bookId)}:';
      await box.deleteAll(
        box.keys
            .whereType<String>()
            .where((key) => key.startsWith(prefix))
            .toList(),
      );
    }
    await box.compact();
  }
}
