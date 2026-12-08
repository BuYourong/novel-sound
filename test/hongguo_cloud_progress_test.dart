import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/hongguo_cloud_progress.dart';
import 'package:fqapp/models/hongguo_cloud_favorite.dart';
import 'package:fqapp/models/media_item.dart';

void main() {
  test('parses video_data episode position and millisecond timestamp', () {
    final rows = [
      {
        'series_id': '7500000000000000001',
        'vid': '7500000000000000002',
        'vid_index': 12,
        'current_play_time': 12345,
        'current_total_time': 90000,
        'last_watch_time': 1765000000,
        'episode_count': 80,
      },
    ];

    final progress = HongguoCloudProgress.parseVideoData(rows).single;

    expect(progress.seriesId, '7500000000000000001');
    expect(progress.episodeId, '7500000000000000002');
    expect(progress.episodeIndex, 11);
    expect(progress.positionSeconds, closeTo(12.345, 0.0001));
    expect(progress.durationSeconds, 90);
    expect(progress.updatedAtMs, 1765000000000);
    expect(progress.episodeCount, 80);
    expect(progress.progress, closeTo(12.345 / 90, 0.0001));
  });

  test('accepts millisecond timestamps and filters malformed identities', () {
    final rows = [
      {
        'book_id': '7500000000000000001',
        'vid': '7500000000000000002',
        'vid_index': 1,
        'current_play_time': 0,
        'current_total_time': 0,
        'last_watch_time': 1765000000123,
      },
      {'series_id': 'bad-id', 'vid': '7500000000000000002'},
      {'series_id': '7500000000000000001', 'vid': ''},
    ];

    final progress = HongguoCloudProgress.parseVideoData(rows);

    expect(progress, hasLength(1));
    expect(progress.single.updatedAtMs, 1765000000123);
    expect(progress.single.episodeIndex, 0);
  });

  test(
    'newer cloud progress wins but zero or stale timestamps never overwrite',
    () {
      expect(
        shouldApplyHongguoCloudProgress(localTimeMs: 100, cloudTimeMs: 200),
        isTrue,
      );
      expect(
        shouldApplyHongguoCloudProgress(localTimeMs: 200, cloudTimeMs: 200),
        isFalse,
      );
      expect(
        shouldApplyHongguoCloudProgress(localTimeMs: 100, cloudTimeMs: 0),
        isFalse,
      );
    },
  );

  test(
    'parses real video_shelf_info favorites without requiring episode ids',
    () {
      final favorites = HongguoCloudFavorite.parseVideoShelfInfo([
        {
          'series_id': '7500000000000000001',
          'series_title': '收藏短剧',
          'series_cover_url': 'https://example.test/cover.jpg',
          'collect_time': 1765000000,
          'video_data': {
            'vid': '7500000000000000002',
            'vid_index': 5,
            'episode_cnt': 80,
          },
        },
        {
          'group_id': '7500000000000000003',
          'series_title': '第二部',
          'collect_time': 1765000000123,
        },
        {'series_id': 'invalid', 'series_title': '忽略'},
      ]);

      expect(favorites, hasLength(2));
      expect(favorites.first.seriesId, '7500000000000000001');
      expect(favorites.first.title, '收藏短剧');
      expect(favorites.first.cover, 'https://example.test/cover.jpg');
      expect(favorites.first.addedAtMs, 1765000000000);
      expect(favorites.first.episodeId, '7500000000000000002');
      expect(favorites.first.episodeIndex, 4);
      expect(favorites.first.episodeCount, 80);
      expect(favorites.last.addedAtMs, 1765000000123);

      final item = favorites.first.toMediaItem();
      expect(item.kind, 'video');
      expect(item.seriesId, '7500000000000000001');
      expect(item.episodeId, '7500000000000000002');
      expect(item.title, '收藏短剧');
    },
  );

  test(
    'favorite content types classify motion comics without title guessing',
    () {
      final favorites = HongguoCloudFavorite.parseVideoShelfInfo([
        {
          'series_id': '7500000000000000010',
          'series_title': '动态漫收藏',
          'video_data': {'content_type': 1004},
          'category_schema': '[{"name":"动态漫"}]',
        },
        {
          'series_id': '7500000000000000011',
          'series_title': '非现实动态漫收藏',
          'video_data': {'content_type': '1007'},
        },
        {
          'series_id': '7500000000000000012',
          'series_title': '普通短剧',
          'video_data': {'content_type': 7},
          'category_schema': '[{"name":"都市"}]',
        },
      ]);

      expect(favorites[0].videoType, VideoTypes.motionComic);
      expect(favorites[0].categories, contains('动态漫'));
      expect(favorites[1].videoType, VideoTypes.motionComic);
      expect(favorites[2].videoType, VideoTypes.liveAction);
    },
  );

  test('shelf row content type is not video classification evidence', () {
    final favorites = HongguoCloudFavorite.parseVideoShelfInfo([
      {
        'series_id': '1001',
        'series_title': '未知类型',
        'content_type': 1,
        'book_type': 2,
      },
    ]);

    expect(favorites.single.videoType, isNull);
    expect(favorites.single.typeResolved, isFalse);
  });

  test('AI classification is merged into motion comic', () {
    expect(
      VideoTypes.fromOfficialFields(aiUsageType: 2),
      VideoTypes.motionComic,
    );
    expect(VideoTypes.fromOfficialFields(aiUsageType: 1), isNull);
    expect(
      VideoTypes.fromOfficialFields(contentTypes: const [1004], aiUsageType: 2),
      VideoTypes.motionComic,
    );
  });

  test('history record keeps stable episode id and seconds for resume', () {
    const progress = HongguoCloudProgress(
      seriesId: '7500000000000000001',
      episodeId: '7500000000000000002',
      episodeIndex: 11,
      positionSeconds: 12.345,
      durationSeconds: 90,
      updatedAtMs: 1765000000000,
      episodeCount: 80,
    );

    final record = progress.toHistoryRecord(title: '测试短剧', cover: '');

    expect(record['kind'], 'video');
    expect(record['source'], 'fanqie');
    expect(record['seriesId'], progress.seriesId);
    expect(record['episodeId'], progress.episodeId);
    expect(record['chapterId'], progress.episodeId);
    expect(record['episode'], 11);
    expect(record['position'], 12.345);
    expect(record['duration'], 90);
    expect(record['time'], 1765000000000);
    expect(record['hongguoCloudImported'], isTrue);
    expect(record['officialAnchor']['vid'], progress.episodeId);
  });
}
