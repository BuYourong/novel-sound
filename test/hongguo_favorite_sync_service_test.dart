import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/hongguo_cloud_favorite.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/models/series_detail.dart';
import 'package:fqapp/services/hongguo_favorite_sync_service.dart';
import 'package:fqapp/services/library_store.dart';

void main() {
  test('parses real shelf list and enriches titles before merging', () async {
    final api = _FakeApi({
      'code': 0,
      'payload': {
        'code': 0,
        'data': {
          'video_shelf_info': [
            {
              'series_id': '1001',
              'series_cover_url': 'cloud-cover',
              'video_data': {'content_type': 1004},
              'collect_time': 1765000000,
            },
            {'series_id': 'bad'},
          ],
        },
      },
    });
    final merged = <HongguoCloudFavorite>[];
    final service = HongguoFavoriteSyncService(
      api: api,
      readLocal: () async => const {},
      merge: (favorites) async {
        merged.addAll(favorites);
        return const HongguoFavoriteMergeResult(addedOrUpdated: 1, skipped: 0);
      },
      detail: (id) async =>
          SeriesDetail(seriesId: id, title: '剧名 $id', cover: 'detail-cover'),
    );

    final result = await service.pullFavorites(cookie: 'sessionid=secret');

    expect(result.total, 1);
    expect(result.addedOrUpdated, 1);
    expect(merged.single.title, '剧名 1001');
    expect(merged.single.cover, 'cloud-cover');
    expect(merged.single.kind, 'video');
    expect(merged.single.videoType, VideoTypes.motionComic);
  });

  test('successful detail without type evidence becomes other', () async {
    var detailCalls = 0;
    final service = HongguoFavoriteSyncService(
      api: _FakeApi(_singleFavoriteResponse()),
      readLocal: () async => const {},
      merge: (_) async =>
          const HongguoFavoriteMergeResult(addedOrUpdated: 1, skipped: 0),
      detail: (id) async {
        detailCalls++;
        return SeriesDetail(seriesId: id, title: '剧名');
      },
    );

    await service.pullFavorites(cookie: 'sessionid=secret');

    expect(detailCalls, 1);
  });

  test('shelf type cache avoids another detail request', () async {
    var detailCalls = 0;
    final merged = <HongguoCloudFavorite>[];
    final service = HongguoFavoriteSyncService(
      api: _FakeApi(_singleFavoriteResponse()),
      readLocal: () async => const {},
      readShelfTypes: () async => {'1001': VideoTypes.ai},
      merge: (favorites) async {
        merged.addAll(favorites);
        return const HongguoFavoriteMergeResult(addedOrUpdated: 1, skipped: 0);
      },
      detail: (id) async {
        detailCalls++;
        return SeriesDetail(seriesId: id, title: '剧名');
      },
    );

    await service.pullFavorites(cookie: 'sessionid=secret');

    expect(detailCalls, 0);
    expect(merged.single.videoType, VideoTypes.motionComic);
    expect(merged.single.typeResolved, isTrue);
  });

  test(
    'metadata outage skips further details and still merges cloud IDs',
    () async {
      final response = <String, dynamic>{
        'code': 0,
        'payload': <String, dynamic>{
          'code': 0,
          'data': <String, dynamic>{
            'video_shelf_info': <dynamic>[
              <String, dynamic>{'series_id': '1001', 'series_title': '云端剧名'},
              <String, dynamic>{'series_id': '1002'},
            ],
          },
        },
      };
      final merged = <HongguoCloudFavorite>[];
      var detailCalls = 0;
      final service = HongguoFavoriteSyncService(
        api: _FakeApi(response),
        readLocal: () async => const {},
        merge: (favorites) async {
          merged.addAll(favorites);
          return const HongguoFavoriteMergeResult(
            addedOrUpdated: 2,
            skipped: 0,
          );
        },
        detail: (_) async {
          detailCalls++;
          throw Exception('main core unavailable');
        },
      );

      final result = await service.pullFavorites(cookie: 'sessionid=secret');

      expect(result.cloudSeriesIds, {'1001', '1002'});
      expect(merged.map((favorite) => favorite.seriesId), ['1001', '1002']);
      expect(detailCalls, 1);
    },
  );

  test('business error is not treated as an empty favorite list', () async {
    final service = HongguoFavoriteSyncService(
      api: _FakeApi({
        'code': 0,
        'payload': {'code': 101108, 'message': 'USER_NOT_LOGIN', 'data': {}},
      }),
      readLocal: () async => const {},
      merge: (_) async =>
          const HongguoFavoriteMergeResult(addedOrUpdated: 0, skipped: 0),
      detail: (_) async => SeriesDetail.empty,
    );

    expect(
      () => service.pullFavorites(cookie: 'sessionid=secret'),
      throwsA(
        isA<HongguoFavoriteException>().having(
          (error) => error.message,
          'message',
          contains('登录'),
        ),
      ),
    );
  });
}

Map<String, dynamic> _singleFavoriteResponse() => {
  'code': 0,
  'payload': {
    'code': 0,
    'data': {
      'video_shelf_info': [
        {'series_id': '1001', 'series_title': '云端剧名'},
      ],
    },
  },
};

class _FakeApi implements HongguoFavoritesApi {
  _FakeApi(this.response);

  final Map<String, dynamic> response;

  @override
  Future<Map<String, dynamic>> hongguoFavorites({
    required String cookie,
    String targetUserId = '',
  }) async => response;
}
