import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/media_item.dart';

/// Catalogues remain in source order. Only this per-book preference changes
/// reading order, so refreshing a directory cannot reverse it a second time.
class ReaderChapterOrder {
  ReaderChapterOrder._();
  static final instance = ReaderChapterOrder._();
  static const _key = 'reader_reversed_books_v1';
  final _reversed = <String>{};
  final _listeners = <String, Set<Future<void> Function()>>{};
  bool _loaded = false;
  Future<void>? _loading;
  Future<void> _writes = Future<void>.value();

  Future<void> load() {
    if (_loaded) return Future<void>.value();
    return _loading ??= _load();
  }

  Future<void> _load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.get(_key);
      _reversed.clear();
      if (raw is List) {
        _reversed.addAll(raw.whereType<String>());
      }
      _loaded = true;
    } catch (_) {
      // Fall back to source order when SharedPreferences is unavailable.
    } finally {
      _loading = null;
    }
  }

  bool isReversed(String bookId) => _reversed.contains(bookId);

  List<Chapter> chapters(String bookId, List<Chapter> source) =>
      List.unmodifiable(isReversed(bookId) ? source.reversed : source);

  VoidCallback subscribe(String bookId, Future<void> Function() listener) {
    (_listeners[bookId] ??= {}).add(listener);
    return () {
      _listeners[bookId]?.remove(listener);
      if (_listeners[bookId]?.isEmpty ?? false) _listeners.remove(bookId);
    };
  }

  Future<void> setReversed(String bookId, bool reversed) {
    final operation = _writes.then((_) async {
      await load();
      final next = {..._reversed};
      reversed ? next.add(bookId) : next.remove(bookId);
      final prefs = await SharedPreferences.getInstance();
      if (isReversed(bookId) != reversed &&
          !await prefs.setStringList(_key, next.toList()..sort())) {
        throw StateError('目录顺序保存失败');
      }
      _reversed
        ..clear()
        ..addAll(next);
      // Finish each live reader/voice queue before the menu reports success.
      Object? failure;
      StackTrace? failureStack;
      for (final listener
          in _listeners[bookId]?.toList() ?? <Future<void> Function()>[]) {
        try {
          await listener();
        } catch (error, stack) {
          failure ??= error;
          failureStack ??= stack;
        }
      }
      if (failure != null) Error.throwWithStackTrace(failure, failureStack!);
    });
    _writes = operation.then<void>((_) {}, onError: (Object _) {});
    return operation;
  }
}
