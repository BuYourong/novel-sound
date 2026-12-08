import 'dart:convert';

import 'media_item.dart';
import 'shelf_identity.dart';

int _integer(dynamic value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  return int.tryParse(value?.toString().trim() ?? '') ?? 0;
}

bool _validSeriesId(String value) =>
    value.length <= 30 && RegExp(r'^[0-9]{1,30}$').hasMatch(value);

/// 红果 `bookshelf/video/list` 中的一条真实追剧收藏。
class HongguoCloudFavorite {
  const HongguoCloudFavorite({
    required this.seriesId,
    required this.title,
    required this.cover,
    required this.addedAtMs,
    this.episodeId = '',
    this.episodeIndex = 0,
    this.episodeCount = 0,
    this.kind = 'video',
    this.categories = const [],
    this.videoType,
    this.typeResolved = false,
  });

  final String seriesId;
  final String title;
  final String cover;
  final int addedAtMs;
  final String episodeId;
  final int episodeIndex;
  final int episodeCount;

  /// 播放与旧存储身份；展示分类以 [videoType] 为准。
  final String kind;
  final List<String> categories;

  /// 已由官方字段确认的分类；null 表示需要详情补全或沿用本机旧分类。
  final String? videoType;

  /// 详情是否已经成功判定。成功但没有明确枚举时也会归为 other。
  final bool typeResolved;

  static List<String> _categoryNames(dynamic schema) {
    if (schema is String && schema.trim().isNotEmpty) {
      try {
        return _categoryNames(jsonDecode(schema));
      } on FormatException {
        return const [];
      }
    }
    final names = <String>[];
    void visit(dynamic value) {
      if (value is Map) {
        final name = value['name']?.toString().trim() ?? '';
        if (name.isNotEmpty) names.add(name);
        visit(value['category_schema'] ?? value['children']);
      } else if (value is Iterable) {
        for (final entry in value) {
          visit(entry);
        }
      }
    }

    visit(schema);
    return names;
  }

  static String? _typeEvidence(Map row, Map video) {
    final categories = _categoryNames(
      row['category_schema'] ?? video['category_schema'],
    );
    return VideoTypes.fromOfficialFields(
      // 外层 row.content_type=1 是书架记录类型，不是 VideoContentType。
      contentTypes: [
        video['content_type'],
        video['video_content_type'],
      ],
      aiUsageType: video['ai_usage_type'] == null
          ? null
          : _integer(video['ai_usage_type']),
      tags: [video['video_tag_info'], video['tag_info']],
      categories: categories,
    );
  }

  static List<HongguoCloudFavorite> parseVideoShelfInfo(dynamic rows) {
    if (rows is! List) return const [];
    final result = <HongguoCloudFavorite>[];
    final seen = <String>{};
    for (final row in rows) {
      if (row is! Map) continue;
      final video = row['video_data'] is Map
          ? row['video_data'] as Map
          : const {};
      final seriesId =
          (row['series_id'] ?? row['group_id'] ?? video['series_id'] ?? '')
              .toString();
      if (!_validSeriesId(seriesId) || !seen.add(seriesId)) continue;
      final rawCollectTime = _integer(row['collect_time']);
      final episodeId = (video['vid'] ?? video['item_id'] ?? '').toString();
      final categories = _categoryNames(
        row['category_schema'] ?? video['category_schema'],
      );
      final videoType = _typeEvidence(row, video);
      result.add(
        HongguoCloudFavorite(
          seriesId: seriesId,
          title: (row['series_title'] ?? video['title'] ?? '').toString(),
          cover: (row['series_cover_url'] ?? video['cover'] ?? '').toString(),
          addedAtMs: rawCollectTime > 0 && rawCollectTime <= 9999999999
              ? rawCollectTime * 1000
              : rawCollectTime,
          episodeId: _validSeriesId(episodeId) ? episodeId : '',
          episodeIndex: (_integer(video['vid_index']) - 1).clamp(0, 1 << 30),
          episodeCount: _integer(video['episode_cnt']).clamp(0, 100000),
          // 不根据外层 content_type=1 改写旧 manju 身份。
          kind: 'video',
          categories: categories,
          videoType: videoType,
          typeResolved: videoType != null,
        ),
      );
    }
    return result;
  }

  MediaItem toMediaItem({String? title, String? cover}) => MediaItem(
    id: seriesId,
    seriesId: seriesId,
    episodeId: episodeId.isEmpty ? null : episodeId,
    kind: kind,
    videoType: videoType,
    source: ShelfIdentity.fanqie,
    title: title?.trim().isNotEmpty == true ? title!.trim() : this.title.trim(),
    cover: cover?.trim().isNotEmpty == true ? cover!.trim() : this.cover.trim(),
    author: '',
    badge: '',
    categories: categories,
    ep: episodeCount > 0 ? '共$episodeCount集' : '',
  );
}
