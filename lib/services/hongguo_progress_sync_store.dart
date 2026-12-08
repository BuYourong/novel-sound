import 'dart:async';

import 'package:hive_ce/hive.dart';

/// 等待上传的单集进度快照。
///
/// [observedAtMs] 是用户产生这条进度时的时间，重试时不能替换成重启后的
/// 当前时间，否则旧设备可能覆盖另一台设备较新的观看记录。
class HongguoProgressPending {
  const HongguoProgressPending({
    required this.entry,
    required this.episodeCount,
    required this.observedAtMs,
    required this.signature,
  });

  final Map<String, dynamic> entry;
  final int episodeCount;
  final int observedAtMs;
  final String signature;

  String get seriesId => entry['seriesId']?.toString() ?? '';
}

/// 红果待发进度的账号级持久化队列。
///
/// 只保存上报所需的播放字段，不保存 Cookie、标题、封面或云端备份内容。
/// 每个账号的每部剧只保留最新一条，避免离线期间堆积大量过期进度。
class HongguoProgressSyncStore {
  HongguoProgressSyncStore([this._openBox]);

  static const boxName = 'hongguo_progress_sync_v1';

  final Future<Box<dynamic>> Function()? _openBox;
  Box<dynamic>? _box;
  Future<void> _writeChain = Future<void>.value();

  Future<void> init() async {
    _box ??= _boxIfOpen ?? await (_openBox?.call() ?? Hive.openBox(boxName));
  }

  Box<dynamic>? get _boxIfOpen {
    final box = _box;
    return box != null && box.isOpen ? box : null;
  }

  String _stateKey(String accountKey) => 'account:$accountKey';

  Future<T> _serialized<T>(Future<T> Function() action) {
    final previous = _writeChain;
    final completer = Completer<void>();
    _writeChain = completer.future;
    return previous.then((_) async {
      try {
        return await action();
      } finally {
        completer.complete();
      }
    });
  }

  Future<List<HongguoProgressPending>> load(String accountKey) async {
    final box = _boxIfOpen;
    if (box == null || accountKey.isEmpty) return const [];
    final raw = box.get(_stateKey(accountKey));
    if (raw is! Map) return const [];
    final rows = <HongguoProgressPending>[];
    for (final value in raw.values) {
      if (value is! Map) continue;
      final entry = _safeEntry(value['entry']);
      final episodeCount = value['episodeCount'];
      final observedAtMs = value['observedAtMs'];
      final signature = value['signature'];
      if (entry == null ||
          episodeCount is! num ||
          observedAtMs is! num ||
          signature is! String) {
        continue;
      }
      if (observedAtMs <= 0) continue;
      rows.add(
        HongguoProgressPending(
          entry: entry,
          episodeCount: episodeCount.toInt().clamp(0, 100000),
          observedAtMs: observedAtMs.toInt(),
          signature: signature,
        ),
      );
    }
    rows.sort((a, b) => a.observedAtMs.compareTo(b.observedAtMs));
    return rows;
  }

  Future<void> save({
    required String accountKey,
    required HongguoProgressPending pending,
  }) {
    if (accountKey.isEmpty || !_validSeriesId(pending.seriesId)) {
      return Future<void>.value();
    }
    return _serialized(() async {
      final rows = await _readRaw(accountKey);
      rows[pending.seriesId] = _encode(pending);
      await _write(accountKey, rows);
    });
  }

  /// 只有同一观看时间的快照才能被删除，防止旧请求误删播放期间的新进度。
  Future<void> remove({
    required String accountKey,
    required String seriesId,
    required int observedAtMs,
  }) {
    if (accountKey.isEmpty || !_validSeriesId(seriesId)) {
      return Future<void>.value();
    }
    return _serialized(() async {
      final rows = await _readRaw(accountKey);
      final current = rows[seriesId];
      if (current is Map && current['observedAtMs'] == observedAtMs) {
        rows.remove(seriesId);
        await _write(accountKey, rows);
      }
    });
  }

  Future<Map<String, dynamic>> _readRaw(String accountKey) async {
    final box = _boxIfOpen;
    if (box == null) throw StateError('红果进度同步存储尚未初始化');
    final raw = box.get(_stateKey(accountKey));
    if (raw is! Map) return <String, dynamic>{};
    return {
      for (final entry in raw.entries)
        if (_validSeriesId(entry.key)) entry.key.toString(): entry.value,
    };
  }

  Future<void> _write(String accountKey, Map<String, dynamic> rows) async {
    final box = _boxIfOpen;
    if (box == null) throw StateError('红果进度同步存储尚未初始化');
    await box.put(_stateKey(accountKey), rows);
  }

  static Map<String, dynamic>? _safeEntry(dynamic raw) {
    if (raw is! Map) return null;
    final seriesId = raw['seriesId'] ?? raw['bookId'] ?? raw['id'];
    final episodeId = raw['episodeId'] ?? raw['chapterId'];
    final episode = raw['episode'];
    if (!_validSeriesId(seriesId) ||
        !_validSeriesId(episodeId) ||
        episode is! num) {
      return null;
    }
    return {
      'kind': raw['kind']?.toString() ?? '',
      'source': raw['source']?.toString() ?? 'fanqie',
      'seriesId': seriesId.toString(),
      'episodeId': episodeId.toString(),
      'chapterId': episodeId.toString(),
      'episode': episode.toInt(),
      'position': (raw['position'] as num?)?.toDouble() ?? 0,
      'duration': (raw['duration'] as num?)?.toDouble() ?? 0,
    };
  }

  static Map<String, dynamic> _encode(HongguoProgressPending pending) {
    final entry = _safeEntry(pending.entry);
    if (entry == null) throw ArgumentError('待上报的短剧进度无效');
    return {
      'entry': entry,
      'episodeCount': pending.episodeCount,
      'observedAtMs': pending.observedAtMs,
      'signature': pending.signature,
    };
  }

  static bool _validSeriesId(dynamic value) {
    final id = value?.toString() ?? '';
    return RegExp(r'^[0-9]{1,30}$').hasMatch(id);
  }
}
