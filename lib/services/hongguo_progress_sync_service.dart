import 'dart:async';

import '../models/media_item.dart';
import '../models/shelf_identity.dart';
import 'api_client.dart';
import 'hongguo_progress_sync_store.dart';

int _milliseconds(num seconds) => (seconds * 1000).round().clamp(0, 1 << 31);

String? _validIdentity(dynamic value) {
  final id = value?.toString().trim() ?? '';
  return RegExp(r'^[0-9]{1,30}$').hasMatch(id) ? id : null;
}

/// 已加载列表可能只是分页的一部分，详情中的完整总集数优先。
int hongguoReportEpisodeCount({
  required int loadedCount,
  required int seriesCount,
}) => seriesCount > 0 ? seriesCount : loadedCount;

/// 构造红果 `book_type=2` 单集进度上报。
///
/// 仅接受播放页产生的视频/漫剧记录；首次登录导入的旧历史不会自动调用此函数。
Map<String, dynamic> hongguoProgressReport({
  required Map<String, dynamic> entry,
  required int episodeCount,
  required int nowMs,
}) {
  if (!isVideoKind(entry['kind']?.toString() ?? '')) {
    throw ArgumentError('只有短剧记录可以上报红果进度');
  }
  if (ShelfIdentity.normalizeSource(
        entry['source']?.toString() ?? ShelfIdentity.fanqie,
      ) !=
      ShelfIdentity.fanqie) {
    throw ArgumentError('非番茄/红果来源的短剧不能上报');
  }
  final seriesId = _validIdentity(
    entry['seriesId'] ?? entry['bookId'] ?? entry['id'],
  );
  final episodeId = _validIdentity(entry['episodeId'] ?? entry['chapterId']);
  if (seriesId == null || episodeId == null) {
    throw ArgumentError('短剧或剧集 ID 无效');
  }
  final rawEpisodeIndex = entry['episode'];
  if (rawEpisodeIndex is! num) {
    throw ArgumentError('缺少已知剧集序号');
  }
  final episodeIndex = rawEpisodeIndex.toInt();
  if (episodeIndex < 0 || episodeIndex > 100000) {
    throw ArgumentError('剧集序号无效');
  }
  final position = _milliseconds((entry['position'] as num?) ?? 0);
  final duration = _milliseconds((entry['duration'] as num?) ?? 0);
  // 使用用户实际产生进度的时间。实时上报时就是当前时间，失败重试时则保留
  // 原始时间，避免重启后的旧位置被当成刚刚观看而覆盖其他设备的新进度。
  if (nowMs < 1600000000000 || nowMs > 20000000000000) {
    throw ArgumentError('观看时间戳无效');
  }
  final progress = duration > 0
      ? (position * 10000 / duration).round().clamp(0, 10000)
      : 0;
  return {
    'book_id': seriesId,
    'item_id': episodeId,
    'vid_index': episodeIndex + 1,
    'current_play_time': position,
    'current_total_time': duration,
    'episode_count': episodeCount.clamp(0, 100000),
    'read_timestamp_ms': nowMs,
    'book_type': 2,
    // 内部统一使用 0..10000 万分比；核心再转换为红果接口的 0..1。
    'progress': progress,
    'player_cumulative_total_duration': position,
  };
}

abstract interface class HongguoProgressTransport {
  Future<void> uploadProgress({
    required String cookie,
    required Map<String, dynamic> entry,
    required int episodeCount,
    required int observedAtMs,
  });
}

/// 每部剧只保留最新一条；失败后退避重试，正式装配会持久化待发快照。
///
/// 不持久化 Cookie；App 重启后只恢复此前已经产生但尚未确认的播放进度，
/// 不会批量补传首次登录前的旧历史。
class HongguoProgressSyncService {
  HongguoProgressSyncService({
    required this.transport,
    required this.cookie,
    this.store,
    this.accountKey,
    this.retryDelay = const Duration(seconds: 20),
    this.reportInterval = const Duration(seconds: 30),
    this.now,
  });

  final HongguoProgressTransport transport;
  final String Function() cookie;
  final HongguoProgressSyncStore? store;
  final String Function()? accountKey;
  final Duration retryDelay;
  final Duration reportInterval;
  final DateTime Function()? now;
  final Map<String, _PendingProgress> _pending = {};
  final Map<String, _LastSent> _lastSent = {};

  /// 明确登录失效时通知协调器清理红果会话；普通网络错误不触发。
  Future<void> Function()? onAuthExpired;
  bool _authExpired = false;
  bool _flushing = false;
  DateTime? _lastFailureAt;
  int _generation = 0;
  bool _storageReady = false;
  String? _restoredAccountKey;

  bool get hasPendingWrites => _pending.isNotEmpty;

  /// 退出或切换账号时调用，防止旧账号的内存进度串到新账号。
  void clear() {
    ++_generation;
    _pending.clear();
    _lastSent.clear();
    _lastFailureAt = null;
    _authExpired = false;
    _restoredAccountKey = null;
  }

  DateTime _now() => now?.call() ?? DateTime.now();

  String? get _persistenceAccountKey {
    final key = accountKey?.call() ?? '';
    return key.isEmpty ? null : key;
  }

  Future<bool> _ensureStorage() async {
    final persistence = store;
    if (persistence == null || _persistenceAccountKey == null) return false;
    if (_storageReady) return true;
    try {
      await persistence.init();
      _storageReady = true;
      return true;
    } catch (_) {
      _storageReady = false;
      return false;
    }
  }

  /// 恢复当前账号上次未确认的进度；只读取已有待发记录，不扫描观看历史。
  Future<void> restorePending() async {
    final key = _persistenceAccountKey;
    if (key == null || _restoredAccountKey == key) return;
    if (!await _ensureStorage()) return;
    if (key != _persistenceAccountKey) return;
    List<HongguoProgressPending> rows;
    try {
      rows = await store!.load(key);
    } catch (_) {
      _storageReady = false;
      return;
    }
    if (key != _persistenceAccountKey) return;
    for (final row in rows) {
      final current = _pending[row.seriesId];
      if (current != null && current.observedAtMs >= row.observedAtMs) {
        continue;
      }
      _pending[row.seriesId] = _PendingProgress(
        entry: row.entry,
        episodeCount: row.episodeCount,
        episodeId: row.entry['episodeId'].toString(),
        signature: row.signature,
        queuedAt: _now(),
        observedAtMs: row.observedAtMs,
      );
    }
    _restoredAccountKey = key;
  }

  Future<void> reportLocalProgress(
    Map<String, dynamic> entry, {
    required int episodeCount,
    bool force = true,
  }) async {
    if (!isVideoKind(entry['kind']?.toString() ?? '')) return;
    final seriesId = entry['seriesId']?.toString() ?? '';
    final episodeId = entry['episodeId']?.toString() ?? '';
    if (seriesId.isEmpty || episodeId.isEmpty) return;
    final observedAtMs = _now().millisecondsSinceEpoch;
    final Map<String, dynamic> report;
    try {
      report = hongguoProgressReport(
        entry: entry,
        episodeCount: episodeCount,
        nowMs: observedAtMs,
      );
    } on ArgumentError {
      return;
    }
    final signature = '${report['item_id']}@${report['current_play_time']}';
    // 有待发记录时不能按上次已发送位置去重：用户可能已经拖回旧位置，
    // 若在这里返回，较新的待发记录会在随后覆盖用户当前选择。
    if (!_pending.containsKey(seriesId) &&
        _lastSent[seriesId]?.signature == signature) {
      return;
    }
    final last = _lastSent[seriesId];
    final previous = _pending[seriesId];
    final baseline = last?.sentAt ?? previous?.queuedAt ?? _now();
    final elapsed = _now().difference(baseline);
    final pending = _PendingProgress(
      entry: Map<String, dynamic>.from(entry),
      episodeCount: episodeCount,
      episodeId: report['item_id'] as String,
      signature: signature,
      // 首次首帧只建立节流基线，不主动上传 0 秒进度。
      queuedAt: baseline,
      observedAtMs: observedAtMs,
    );
    _pending[seriesId] = pending;
    await _persistPending(pending);
    if (force || elapsed >= reportInterval) {
      await flushPendingProgress();
    }
  }

  Future<void> _persistPending(_PendingProgress pending) async {
    final key = _persistenceAccountKey;
    if (key == null || !await _ensureStorage()) return;
    if (key != _persistenceAccountKey ||
        !identical(_pending[pending.seriesId], pending)) {
      return;
    }
    try {
      await store!.save(
        accountKey: key,
        pending: HongguoProgressPending(
          entry: pending.entry,
          episodeCount: pending.episodeCount,
          observedAtMs: pending.observedAtMs,
          signature: pending.signature,
        ),
      );
    } catch (_) {
      // 磁盘故障不影响本次内存上传；下次产生进度时会再次尝试持久化。
      _storageReady = false;
    }
  }

  Future<void> _removePersisted(
    String? accountKey,
    _PendingProgress pending,
  ) async {
    if (accountKey == null || store == null) return;
    await store!.remove(
      accountKey: accountKey,
      seriesId: pending.seriesId,
      observedAtMs: pending.observedAtMs,
    );
  }

  Future<void> flushPendingProgress({bool force = false}) async {
    if (_flushing || _authExpired) return;
    if (!force &&
        _lastFailureAt != null &&
        _now().difference(_lastFailureAt!) < retryDelay) {
      return;
    }
    final sessionCookie = cookie();
    if (sessionCookie.isEmpty) return;
    final persistenceKey = _persistenceAccountKey;
    _flushing = true;
    final generation = _generation;
    var failed = false;
    try {
      await restorePending();
      if (generation != _generation || _pending.isEmpty) return;
      for (final seriesId in _pending.keys.toList(growable: false)) {
        if (generation != _generation) break;
        final pending = _pending[seriesId];
        if (pending == null) continue;
        try {
          await transport.uploadProgress(
            cookie: sessionCookie,
            entry: pending.entry,
            episodeCount: pending.episodeCount,
            observedAtMs: pending.observedAtMs,
          );
          if (generation != _generation) continue;
          // 请求期间可能已经产生更新进度，只能删除这次发送的快照。
          if (identical(_pending[seriesId], pending)) {
            await _removePersisted(persistenceKey, pending);
          }
          if (generation != _generation) continue;
          if (identical(_pending[seriesId], pending)) {
            _pending.remove(seriesId);
            _lastSent[seriesId] = _LastSent(
              episodeId: pending.episodeId,
              signature: pending.signature,
              sentAt: _now(),
            );
          }
        } on ApiException catch (error) {
          if (generation != _generation) continue;
          failed = true;
          if (error.upstreamCode == 101108 ||
              error.upstreamCode == 401 ||
              error.upstreamCode == 403) {
            _authExpired = true;
            await onAuthExpired?.call();
            break;
          }
        } catch (_) {
          if (generation == _generation) failed = true;
        }
      }
    } finally {
      if (generation == _generation) {
        _lastFailureAt = failed ? _now() : null;
      }
      _flushing = false;
      // 切集或账号切换时，新请求可能与旧的进行中请求合并；现在补一次发送。
      if (_pending.isNotEmpty && !_authExpired) {
        unawaited(flushPendingProgress());
      }
    }
  }
}

class _PendingProgress {
  const _PendingProgress({
    required this.entry,
    required this.episodeCount,
    required this.episodeId,
    required this.signature,
    required this.queuedAt,
    required this.observedAtMs,
  });

  final Map<String, dynamic> entry;
  final int episodeCount;
  final String episodeId;
  final String signature;
  final DateTime queuedAt;
  final int observedAtMs;

  String get seriesId => entry['seriesId'].toString();
}

class _LastSent {
  const _LastSent({
    required this.episodeId,
    required this.signature,
    required this.sentAt,
  });

  final String episodeId;
  final String signature;
  final DateTime sentAt;
}
