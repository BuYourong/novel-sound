import '../models/shelf_identity.dart';

int _integer(dynamic value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  return int.tryParse(value?.toString().trim() ?? '') ?? 0;
}

bool _validId(String value) =>
    value.length <= 30 && RegExp(r'^[0-9]{1,30}$').hasMatch(value);

/// 红果 `book_type=2` 的一条云端短剧续播记录。
///
/// `current_play_time` / `current_total_time` 以毫秒计，而本机历史的
/// `position` / `duration` 以秒计；转换只发生在这一层。
class HongguoCloudProgress {
  const HongguoCloudProgress({
    required this.seriesId,
    required this.episodeId,
    required this.episodeIndex,
    required this.positionSeconds,
    required this.durationSeconds,
    required this.updatedAtMs,
    this.episodeCount = 0,
  });

  final String seriesId;
  final String episodeId;
  final int episodeIndex;
  final double positionSeconds;
  final double durationSeconds;
  final int updatedAtMs;
  final int episodeCount;

  double get progress =>
      durationSeconds > 0 ? (positionSeconds / durationSeconds).clamp(0, 1) : 0;

  static List<HongguoCloudProgress> parseVideoData(dynamic rows) {
    if (rows is! List) return const [];
    final result = <HongguoCloudProgress>[];
    final seen = <String>{};
    for (final row in rows) {
      if (row is! Map) continue;
      final seriesId = (row['series_id'] ?? row['book_id'])?.toString() ?? '';
      final episodeId = (row['vid'] ?? row['item_id'])?.toString() ?? '';
      if (!_validId(seriesId) || !_validId(episodeId)) continue;
      if (!seen.add(seriesId)) continue;
      final rawTimestamp = _integer(row['last_watch_time']);
      result.add(
        HongguoCloudProgress(
          seriesId: seriesId,
          episodeId: episodeId,
          episodeIndex: (_integer(row['vid_index']) - 1).clamp(0, 1 << 30),
          positionSeconds: _integer(row['current_play_time']) / 1000,
          durationSeconds: _integer(row['current_total_time']) / 1000,
          updatedAtMs: rawTimestamp > 0 && rawTimestamp <= 9999999999
              ? rawTimestamp * 1000
              : rawTimestamp,
          episodeCount: _integer(row['episode_count']).clamp(0, 100000),
        ),
      );
    }
    result.sort((a, b) => b.updatedAtMs.compareTo(a.updatedAtMs));
    return result;
  }

  Map<String, dynamic> toHistoryRecord({
    required String title,
    required String cover,
    String? videoType,
    List<String> categories = const [],
    bool metadataOnly = false,
  }) => {
    'id': seriesId,
    'bookId': seriesId,
    'seriesId': seriesId,
    'kind': 'video',
    'videoType': ?videoType,
    if (categories.isNotEmpty) 'categories': categories,
    if (metadataOnly) 'metadataOnly': true,
    'source': ShelfIdentity.fanqie,
    'title': title,
    if (cover.isNotEmpty) 'cover': cover,
    'episodeId': episodeId,
    'chapterId': episodeId,
    'episode': episodeIndex,
    'progress': progress,
    'position': positionSeconds,
    'duration': durationSeconds,
    'maxScroll': durationSeconds,
    'time': updatedAtMs,
    'hongguoCloudImported': true,
    'officialAnchor': {
      'series_id': seriesId,
      'vid': episodeId,
      'vid_index': episodeIndex + 1,
      'current_play_time': (positionSeconds * 1000).round(),
      'current_total_time': (durationSeconds * 1000).round(),
      'last_watch_time': updatedAtMs,
      'book_type': 2,
    },
  };
}

bool shouldApplyHongguoCloudProgress({
  required int localTimeMs,
  required int cloudTimeMs,
}) => cloudTimeMs > 0 && cloudTimeMs > localTimeMs;
