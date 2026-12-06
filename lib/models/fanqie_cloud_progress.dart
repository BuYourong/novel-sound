/// 番茄账号云端阅读进度的安全转换层。
///
/// App 的 `progress_rate` 是 0..1 字符串，网页更新接口的 `read_progress`
/// 是 0..10000 的总进度。两者都不是本地阅读器的滚动像素或章节内偏移。
library;

int _integer(dynamic value, {int fallback = 0}) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  return int.tryParse(value?.toString().trim() ?? '') ?? fallback;
}

double _ratio(dynamic value, {int basisPoints = 10000}) {
  if (value == null) return 0;
  if (value is num) {
    // App progress_rate 本身是比例；网页 read_progress 是万分比。
    if (value > 1 && value <= basisPoints) return value / basisPoints;
    return value.clamp(0, 1).toDouble();
  }
  final text = value.toString().trim();
  final parsed = double.tryParse(text);
  if (parsed == null || !parsed.isFinite || parsed <= 0) return 0;
  if (parsed > 1 && parsed <= basisPoints) return parsed / basisPoints;
  return parsed.clamp(0, 1).toDouble();
}

int _timestampMs(Map raw) {
  final explicit = _integer(raw['read_timestamp_ms']);
  if (explicit > 0) return explicit;
  final seconds = _integer(raw['read_timestamp']);
  return seconds > 0 ? seconds * 1000 : 0;
}

class FanqieCloudProgress {
  const FanqieCloudProgress({
    required this.bookId,
    required this.itemId,
    required this.readAtMs,
    required this.totalProgress,
    this.chapterIndex,
    this.paragraphId = '',
    this.paragraphOffset = 0,
    this.pageProgress = 0,
    this.raw = const {},
  });

  final String bookId;
  final String itemId;
  final int readAtMs;
  final double totalProgress;

  /// 官方章节 order 从 1 开始；无法取得时为 null，不能伪造第 0 章。
  final int? chapterIndex;
  final String paragraphId;
  final int paragraphOffset;
  final double pageProgress;
  final Map<String, dynamic> raw;

  static List<FanqieCloudProgress> parseResponse(Map<String, dynamic> payload) {
    final data = payload['data'];
    final list = data is List
        ? data
        : data is Map && data['list'] is List
        ? data['list'] as List
        : const [];
    return [
      for (final entry in list)
        if (entry is Map) ?fromRaw(entry),
    ];
  }

  static FanqieCloudProgress? fromRaw(Map raw) {
    final bookId = raw['book_id_str']?.toString() ?? raw['book_id']?.toString();
    final itemId = raw['item_id']?.toString() ?? '';
    if (bookId == null || bookId.isEmpty || itemId.isEmpty) return null;
    if (raw['book_type'] != null && raw['book_type'].toString() != '0') {
      return null;
    }
    final order = _integer(raw['order'], fallback: -1);
    final paragraph = raw['paragraph_id']?.toString() ?? '';
    return FanqieCloudProgress(
      bookId: bookId,
      itemId: itemId,
      readAtMs: _timestampMs(raw),
      totalProgress: _ratio(raw['progress_rate'] ?? raw['read_progress']),
      chapterIndex: order > 0 ? order - 1 : null,
      paragraphId: paragraph == '10000' ? '' : paragraph,
      paragraphOffset: _integer(raw['paragraph_offset']),
      pageProgress: _ratio(raw['page_progress_rate']),
      raw: {
        for (final key in const [
          'order',
          'real_chapter_order',
          'paragraph_id',
          'paragraph_offset',
          'item_progress_rate',
          'progress_rate',
          'page_progress_rate',
        ])
          if (raw[key] != null) key: raw[key],
      },
    );
  }

  Map<String, dynamic> toHistoryRecord() => {
    'id': bookId,
    'bookId': bookId,
    'kind': 'book',
    'chapterId': itemId,
    if (chapterIndex != null) 'episode': chapterIndex,
    'progress': totalProgress,
    'time': readAtMs,
    'fanqieImported': true,
    'officialAnchor': raw,
  };
}

bool shouldApplyFanqieCloudProgress({
  required int localTimeMs,
  required int cloudTimeMs,
  required bool localHasPosition,
}) {
  if (cloudTimeMs <= 0) return false;
  if (!localHasPosition) return true;
  return cloudTimeMs > localTimeMs;
}

/// 构造官方 App `read_progress/upload` 的进度字段。
///
/// `item_id` 负责定位当前章节，`progress_rate` 是全书 0..1 进度；这里不发送
/// 本地段落、滚动像素或文本偏移，避免把不同排版体系的位置误当成官方锚点。
Map<String, dynamic> fanqieProgressReport({
  required String bookId,
  required String itemId,
  required double localProgress,
  required int nowMs,
}) {
  final ratio = (localProgress.clamp(0, 1) * 10000).round() / 10000;
  return {
    'book_id': bookId,
    'item_id': itemId,
    'progress_rate': ratio.toStringAsFixed(4),
    'read_timestamp_ms': nowMs,
    'book_type': 0,
    'genre_type': '0',
  };
}
