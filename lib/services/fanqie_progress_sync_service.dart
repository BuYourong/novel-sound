import 'dart:async';

import '../models/fanqie_cloud_progress.dart';
import '../models/shelf_identity.dart';

abstract interface class FanqieCloudTransport {
  Future<List<FanqieCloudProgress>> fetchProgress();
  Future<void> reportProgress(Map<String, dynamic> report);
}

abstract interface class FanqieProgressHistory {
  Future<Map<String, dynamic>?> historyEntry(String id);
  Future<void> mergeCloudProgress(List<Map<String, dynamic>> records);
}

class FanqiePullResult {
  const FanqiePullResult({
    required this.total,
    required this.merged,
    this.shelfChanged,
  });
  final int total;
  final int merged;

  /// 本次实际处理的书架记录数；null 表示书架同步被节流或失败。
  final int? shelfChanged;

  FanqiePullResult withShelfChanged(int? value) =>
      FanqiePullResult(total: total, merged: merged, shelfChanged: value);
}

/// 账号云进度同步：只合并较新的云端位置，只上报本次阅读产生的新进度。
///
/// 首次登录不批量上传旧历史；离线失败仅保留每本书最新一条待上报记录。
class FanqieProgressSyncService {
  FanqieProgressSyncService({
    required this.cloud,
    required this.history,
    this.retryDelay = const Duration(seconds: 20),
    this.reportInterval = const Duration(seconds: 30),
  });

  final FanqieCloudTransport cloud;
  final FanqieProgressHistory history;
  final Duration retryDelay;
  final Duration reportInterval;
  final Map<String, Map<String, dynamic>> _pending = {};
  final Map<String, _LastReport> _lastSent = {};
  final Map<String, String> _lastSentSignature = {};
  bool _pulling = false;
  bool _retrying = false;
  DateTime? _lastFailureAt;

  bool get hasPendingWrites => _pending.isNotEmpty;

  Future<FanqiePullResult> pullCloudProgress() async {
    if (_pulling) return const FanqiePullResult(total: 0, merged: 0);
    _pulling = true;
    try {
      final list = await cloud.fetchProgress();
      final records = <Map<String, dynamic>>[];
      for (final progress in list) {
        final local = await history.historyEntry(progress.bookId);
        final hasPosition =
            local?['chapterId'] != null ||
            local?['episode'] != null ||
            local?['positionVersion'] != null;
        if (!shouldApplyFanqieCloudProgress(
          localTimeMs: (local?['time'] as num?)?.toInt() ?? 0,
          cloudTimeMs: progress.readAtMs,
          localHasPosition: hasPosition,
        )) {
          continue;
        }
        records.add(progress.toHistoryRecord());
      }
      if (records.isNotEmpty) await history.mergeCloudProgress(records);
      return FanqiePullResult(total: list.length, merged: records.length);
    } finally {
      _pulling = false;
    }
  }

  Future<void> reportLocalProgress(
    Map<String, dynamic> entry, {
    int? nowMs,
  }) async {
    if (entry['kind'] != 'book') return;
    final source = ShelfIdentity.normalizeSource(
      entry['source']?.toString() ?? '',
    );
    if (source != ShelfIdentity.fanqie) return;
    final bookId = entry['bookId']?.toString() ?? entry['id']?.toString() ?? '';
    final chapterId = entry['chapterId']?.toString() ?? '';
    if (bookId.isEmpty || chapterId.isEmpty) return;
    final progress = (entry['progress'] as num?)?.toDouble() ?? 0;
    final report = fanqieProgressReport(
      bookId: bookId,
      itemId: chapterId,
      localProgress: progress,
      nowMs: nowMs ?? DateTime.now().millisecondsSinceEpoch,
    );
    final signature = '$chapterId@${report['progress_rate']}';
    if (_lastSentSignature[bookId] == signature) return;
    final last = _lastSent[bookId];
    final chapterChanged = last?.chapterId != chapterId;
    final elapsed = last == null
        ? reportInterval
        : DateTime.now().difference(last.sentAt);
    final intervalElapsed =
        reportInterval == Duration.zero || elapsed >= reportInterval;
    _pending[bookId] = report;
    // 切章优先发送；同一章内最多每 30 秒一次。失败后仍受 retryDelay 退避限制，
    // 退出阅读或回前台时的强制 flush 可以立即补发。
    if (chapterChanged || last == null || intervalElapsed) {
      await _flushPending();
    }
  }

  /// 退出阅读或回前台时调用：即使未到周期也发送最新值。
  Future<void> flushPendingProgress() => _flushPending(force: true);

  Future<void> retryPendingWrites() => _flushPending();

  Future<void> _flushPending({bool force = false}) async {
    if (_retrying || _pending.isEmpty) return;
    final now = DateTime.now();
    if (!force &&
        _lastFailureAt != null &&
        now.difference(_lastFailureAt!) < retryDelay) {
      return;
    }
    _retrying = true;
    var anyFailure = false;
    try {
      final ids = _pending.keys.toList(growable: false);
      for (final bookId in ids) {
        final report = _pending[bookId];
        if (report == null) continue;
        try {
          await cloud.reportProgress(report);
          _pending.remove(bookId);
          final chapter = report['item_id'];
          final points = report['progress_rate'];
          _lastSentSignature[bookId] = '$chapter@$points';
          _lastSent[bookId] = _LastReport(
            chapterId: '$chapter',
            sentAt: DateTime.now(),
          );
        } catch (_) {
          // 保留最新值，下次回前台或退避结束后再发；不阻塞本地阅读保存。
          anyFailure = true;
        }
      }
    } finally {
      _lastFailureAt = anyFailure ? DateTime.now() : null;
      _retrying = false;
    }
  }
}

class _LastReport {
  const _LastReport({required this.chapterId, required this.sentAt});
  final String chapterId;
  final DateTime sentAt;
}
