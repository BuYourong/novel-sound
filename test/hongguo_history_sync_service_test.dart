import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/series_detail.dart';
import 'package:fqapp/services/hongguo_history_sync_service.dart';

void main() {
  test(
    'rejects upstream business errors instead of treating them as empty',
    () async {
      final api = _FakeApi(
        response: {
          'code': 0,
          'payload': {'code': 101108, 'message': 'USER_NOT_LOGIN', 'data': []},
        },
      );
      final service = HongguoHistorySyncService(
        api: api,
        readLocal: () async => const {},
        merge: (_) async => 0,
        detail: (_) async => SeriesDetail.empty,
      );

      expect(
        () => service.pullHistory(cookie: 'sessionid=secret'),
        throwsA(
          isA<HongguoHistoryException>()
              .having((error) => error.message, 'message', contains('登录'))
              .having((error) => error.authExpired, 'authExpired', isTrue),
        ),
      );
      expect(api.cookieInLogs, isFalse);
    },
  );

  test('requires video_data before accepting an empty cloud history', () async {
    final service = HongguoHistorySyncService(
      api: _FakeApi(
        response: {
          'code': 0,
          'payload': {'code': 0, 'data': {}},
        },
      ),
      readLocal: () async => const {},
      merge: (_) async => 0,
      detail: (_) async => SeriesDetail.empty,
    );

    expect(
      () => service.pullHistory(cookie: 'sessionid=secret'),
      throwsA(isA<HongguoHistoryException>()),
    );
  });

  test('accepts video_data at the top level of the real response', () async {
    final api = _FakeApi(
      response: {
        'code': 0,
        'payload': {
          'code': 0,
          'data': [],
          'local_book_data': [],
          'message': 'success',
          'video_data': [_cloudRow(seriesId: '1001', time: 1765000000)],
        },
      },
    );
    final records = <Map<String, dynamic>>[];
    final service = HongguoHistorySyncService(
      api: api,
      readLocal: () async => const {},
      merge: (incoming) async {
        records.addAll(incoming);
        return incoming.length;
      },
      detail: (_) async => SeriesDetail.empty,
    );

    final result = await service.pullHistory(cookie: 'sessionid=secret');

    expect(result.total, 1);
    expect(result.merged, 1);
    expect(records.single['seriesId'], '1001');
  });

  test('pulls newer rows, enriches metadata and merges once', () async {
    final api = _FakeApi(
      response: {
        'code': 0,
        'payload': {
          'code': 0,
          'data': {
            'video_data': [
              _cloudRow(seriesId: '1001', time: 1765000000),
              _cloudRow(seriesId: '1002', time: 1764000000),
            ],
          },
        },
      },
    );
    var mergeCalls = 0;
    final detailIds = <String>[];
    List<Map<String, dynamic>>? merged;
    final service = HongguoHistorySyncService(
      api: api,
      readLocal: () async => {
        '1001': {
          'time': 1764000000000,
          'title': '已有剧名',
          'cover': 'old-cover',
          'videoType': 'live_action',
        },
        '1002': {'time': 1764000000000},
      },
      merge: (records) async {
        mergeCalls++;
        merged = records;
        return records.length;
      },
      detail: (id) async {
        detailIds.add(id);
        return SeriesDetail(seriesId: id, title: '剧名 $id', cover: 'cover-$id');
      },
    );

    final result = await service.pullHistory(cookie: 'sessionid=secret');

    expect(result.total, 2);
    expect(result.selected, 2);
    expect(result.merged, 2);
    expect(mergeCalls, 1);
    expect(merged, hasLength(2));
    final newer = merged!.firstWhere((row) => row['seriesId'] == '1001');
    expect(newer['metadataOnly'], isNull);
    // 已有完整资料和显式分类时不请求详情，也不允许空资料覆盖。
    expect(newer['title'], '已有剧名');
    final metadataOnly = merged!.firstWhere((row) => row['seriesId'] == '1002');
    expect(metadataOnly['metadataOnly'], isTrue);
    expect(detailIds, ['1002']);
  });

  test(
    'metadata outage stops repeated detail waits but keeps importing',
    () async {
      final records = <Map<String, dynamic>>[];
      var detailCalls = 0;
      final service = HongguoHistorySyncService(
        api: _FakeApi(
          response: {
            'code': 0,
            'payload': {
              'code': 0,
              'data': {
                'video_data': [
                  _cloudRow(seriesId: '1001', time: 1765000000),
                  _cloudRow(seriesId: '1002', time: 1765000001),
                ],
              },
            },
          },
        ),
        readLocal: () async => const {},
        merge: (incoming) async {
          records.addAll(incoming);
          return incoming.length;
        },
        detail: (_) async {
          detailCalls++;
          throw Exception('main core unavailable');
        },
      );

      final result = await service.pullHistory(cookie: 'sessionid=secret');

      expect(result.merged, 2);
      expect(records.map((row) => row['seriesId']).toSet(), {'1001', '1002'});
      expect(detailCalls, 1);
    },
  );

  test(
    'account change before merge discards the stale cloud response',
    () async {
      var mergeCalls = 0;
      var cookieStillCurrent = true;
      final service = HongguoHistorySyncService(
        api: _FakeApi(
          response: {
            'code': 0,
            'payload': {
              'code': 0,
              'data': {
                'video_data': [_cloudRow(seriesId: '1001', time: 1765000000)],
              },
            },
          },
        ),
        readLocal: () async => const {},
        merge: (_) async {
          mergeCalls++;
          return 1;
        },
        detail: (_) async => SeriesDetail.empty,
        canMerge: () => cookieStillCurrent,
      );

      final future = service.pullHistory(cookie: 'sessionid=secret');
      cookieStillCurrent = false;
      final result = await future;

      expect(mergeCalls, 0);
      expect(result.merged, 0);
    },
  );

  test(
    'stale progress still resolves missing video type as metadata only',
    () async {
      final api = _FakeApi(
        response: {
          'code': 0,
          'payload': {
            'code': 0,
            'data': {
              'video_data': [_cloudRow(seriesId: '1001', time: 1765000000)],
            },
          },
        },
      );
      final records = <Map<String, dynamic>>[];
      final service = HongguoHistorySyncService(
        api: api,
        readLocal: () async => {
          '1001': {
            'time': 1765000000000,
            'title': '已有剧名',
            'episodeId': 'local',
          },
        },
        merge: (incoming) async {
          records.addAll(incoming);
          return incoming.length;
        },
        detail: (id) async => SeriesDetail(
          seriesId: id,
          title: '已有剧名',
          videoType: 'motion_comic',
          categories: const ['动态漫'],
        ),
      );

      final result = await service.pullHistory(cookie: 'sessionid=secret');

      expect(result.selected, 1);
      expect(records.single['metadataOnly'], isTrue);
      expect(records.single['videoType'], 'motion_comic');
      expect(records.single['categories'], ['动态漫']);
    },
  );

  test(
    'missing metadata still imports by ID without blocking other series',
    () async {
      final api = _FakeApi(
        response: {
          'code': 0,
          'payload': {
            'code': 0,
            'data': {
              'video_data': [_cloudRow(seriesId: '1001', time: 1765000000)],
            },
          },
        },
      );
      final records = <Map<String, dynamic>>[];
      final service = HongguoHistorySyncService(
        api: api,
        readLocal: () async => const {},
        merge: (incoming) async {
          records.addAll(incoming);
          return incoming.length;
        },
        detail: (_) async => throw Exception('network unavailable'),
      );

      final result = await service.pullHistory(cookie: 'sessionid=secret');

      expect(result.merged, 1);
      expect(records.single['seriesId'], '1001');
      expect(records.single['title'], '');
    },
  );
}

Map<String, dynamic> _cloudRow({required String seriesId, required int time}) =>
    {
      'series_id': seriesId,
      'vid': '900$seriesId',
      'vid_index': 4,
      'current_play_time': 12000,
      'current_total_time': 60000,
      'last_watch_time': time,
      'episode_count': 30,
    };

class _FakeApi implements HongguoHistoryApi {
  _FakeApi({required this.response});

  final Map<String, dynamic> response;
  final List<String> detailIds = [];
  bool cookieInLogs = false;

  @override
  Future<Map<String, dynamic>> hongguoHistory({
    required String cookie,
    int limit = 50,
  }) async {
    if (cookie.contains('secret')) cookieInLogs = false;
    return response;
  }

  @override
  Future<SeriesDetail> seriesDetail(
    String seriesId, {
    bool strict = false,
  }) async {
    detailIds.add(seriesId);
    return SeriesDetail(title: '剧名 $seriesId', cover: 'cover-$seriesId');
  }
}
