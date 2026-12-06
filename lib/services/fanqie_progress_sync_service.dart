import 'dart:async';

import '../models/book_detail.dart';
import '../models/fanqie_cloud_progress.dart';
import '../models/shelf_identity.dart';

abstract interface class FanqieCloudTransport {
  Future<List<FanqieCloudProgress>> fetchProgress();
  Future<void> reportProgress(Map<String, dynamic> report);
}

abstract interface class FanqieProgressHistory {
  Future<Map<String, dynamic>?> historyEntry(String id);
  Future<List<Map<String, dynamic>>> historyEntries();
  Future<void> mergeCloudProgress(List<Map<String, dynamic>> records);
  Future<void> fillHistoryMetadata(List<Map<String, dynamic>> records);
}

typedef FanqieShelfMetadataLoader =
    Map<String, dynamic>? Function(String bookId);
typedef FanqieBookMetadataLoader =
    Future<Map<String, dynamic>> Function(String bookId);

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
    this.shelfMetadata,
    this.bookMetadataLoader,
    this.retryDelay = const Duration(seconds: 20),
    this.reportInterval = const Duration(seconds: 30),
  });

  final FanqieCloudTransport cloud;
  final FanqieProgressHistory history;
  final FanqieShelfMetadataLoader? shelfMetadata;
  final FanqieBookMetadataLoader? bookMetadataLoader;
  final Duration retryDelay;
  final Duration reportInterval;
  final Map<String, Map<String, dynamic>> _pending = {};
  final Map<String, _LastReport> _lastSent = {};
  final Map<String, String> _lastSentSignature = {};
  final Set<String> _requestedMetadata = {};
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
        records.add(
          _withDisplayMetadata(progress.toHistoryRecord(), local: local),
        );
      }
      await _fillDisplayMetadata(records);
      if (records.isNotEmpty) await history.mergeCloudProgress(records);
      await _backfillHistoryMetadata();
      return FanqiePullResult(total: list.length, merged: records.length);
    } finally {
      _pulling = false;
    }
  }

  /// Fills only absent display fields. Shelf metadata is free and immediate;
  /// detail requests are limited to the books that still need an identity.
  Future<void> _fillDisplayMetadata(List<Map<String, dynamic>> records) async {
    final missing = <Map<String, dynamic>>[];
    for (final record in records) {
      final bookId = record['id'].toString();
      final shelf = shelfMetadata?.call(bookId);
      _withDisplayMetadata(record, local: shelf);
      if (_needsBookDetail(record) && !_requestedMetadata.contains(bookId)) {
        missing.add(record);
      }
    }
    if (missing.isEmpty || bookMetadataLoader == null) return;
    var next = 0;
    Future<void> worker() async {
      while (true) {
        final index = next++;
        if (index >= missing.length) return;
        final record = missing[index];
        _requestedMetadata.add(record['id'].toString());
        try {
          final payload = await bookMetadataLoader!(record['id'].toString());
          final detail = BookDetail.fromPayload(payload);
          _withDisplayMetadata(
            record,
            local: {
              'title': detail.title,
              'cover': detail.cover,
              'author': detail.author.name,
            },
            replacePlaceholder: true,
          );
        } catch (_) {
          // Progress is still useful without metadata; retry after restart.
        }
      }
    }

    await Future.wait([
      for (var i = 0; i < 4 && i < missing.length; i++) worker(),
    ]);
  }

  static bool _needsBookDetail(Map<String, dynamic> record) =>
      _missingTitle(record['title']) || _displayValue(record['cover']).isEmpty;

  static bool _missingTitle(dynamic value) {
    final title = _displayValue(value);
    return title.isEmpty || const {'未知', '未知作品', '未知书籍'}.contains(title);
  }

  static String _displayValue(dynamic value) => value?.toString().trim() ?? '';

  /// Repair cloud-created skeletons without touching their reading positions.
  /// A small batch per pull bounds startup traffic for a large imported shelf.
  Future<void> _backfillHistoryMetadata() async {
    if (bookMetadataLoader == null) return;
    final candidates = (await history.historyEntries())
        .where((entry) {
          if (entry['kind']?.toString() != 'book') return false;
          if (ShelfIdentity.normalizeSource(
                entry['source']?.toString() ?? ShelfIdentity.fanqie,
              ) !=
              ShelfIdentity.fanqie) {
            return false;
          }
          if (entry['chapterId']?.toString().trim().isEmpty ?? true) {
            return false;
          }
          if (!_needsBookDetail(entry)) return false;
          return !_requestedMetadata.contains(entry['id'].toString());
        })
        .take(20)
        .map(Map<String, dynamic>.from)
        .toList();
    if (candidates.isEmpty) return;
    final missingFields = <String, List<String>>{
      for (final entry in candidates)
        entry['id'].toString(): [
          for (final field in const ['title', 'cover', 'author'])
            if (_displayValue(entry[field]).isEmpty) field,
        ],
    };
    await _fillDisplayMetadata(candidates);
    final resolved = <Map<String, dynamic>>[];
    for (final entry in candidates) {
      final added = missingFields[entry['id'].toString()]!.any(
        (field) => _displayValue(entry[field]).isNotEmpty,
      );
      if (added) resolved.add(entry);
    }
    if (resolved.isNotEmpty) await history.fillHistoryMetadata(resolved);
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

/// Cloud progress contains only playback anchors. Keep display metadata from
/// the local record so a newer cloud chapter does not erase the book identity.
Map<String, dynamic> _withDisplayMetadata(
  Map<String, dynamic> record, {
  Map<String, dynamic>? local,
  bool replacePlaceholder = false,
}) {
  for (final field in const ['title', 'cover', 'author']) {
    final current = record[field];
    final missing = field == 'title' && replacePlaceholder
        ? FanqieProgressSyncService._missingTitle(current)
        : current == null || '$current'.trim().isEmpty;
    final value = local?[field];
    if (missing && value is String && value.trim().isNotEmpty) {
      if (field == 'title' &&
          replacePlaceholder &&
          {'未知', '未知作品', '未知书籍'}.contains(value.trim())) {
        continue;
      }
      record[field] = value;
    }
  }
  return record;
}

class _LastReport {
  const _LastReport({required this.chapterId, required this.sentAt});
  final String chapterId;
  final DateTime sentAt;
}
