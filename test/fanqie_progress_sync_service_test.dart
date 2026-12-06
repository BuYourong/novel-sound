import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/fanqie_cloud_progress.dart';
import 'package:fqapp/services/fanqie_progress_sync_service.dart';

class _FakeCloud implements FanqieCloudTransport {
  int reads = 0;
  int writes = 0;
  final List<Map<String, dynamic>> reports = [];
  List<FanqieCloudProgress> cloud = const [];
  Object? readError;
  Object? writeError;

  @override
  Future<List<FanqieCloudProgress>> fetchProgress() async {
    reads++;
    if (readError != null) throw readError!;
    return cloud;
  }

  @override
  Future<void> reportProgress(Map<String, dynamic> report) async {
    writes++;
    if (writeError != null) throw writeError!;
    reports.add(report);
  }
}

class _FakeHistory implements FanqieProgressHistory {
  final Map<String, Map<String, dynamic>> records = {};
  final List<Map<String, dynamic>> merges = [];
  final List<Map<String, dynamic>> metadataWrites = [];

  @override
  Future<Map<String, dynamic>?> historyEntry(String id) async => records[id];

  @override
  Future<List<Map<String, dynamic>>> historyEntries() async =>
      records.values.toList();

  @override
  Future<void> mergeCloudProgress(List<Map<String, dynamic>> records) async {
    merges.addAll(records);
    for (final record in records) {
      this.records[record['id'] as String] = record;
    }
  }

  @override
  Future<void> fillHistoryMetadata(List<Map<String, dynamic>> records) async {
    metadataWrites.addAll(records);
  }
}

void main() {
  test('pull merges only cloud records newer than local positions', () async {
    final cloud = _FakeCloud()
      ..cloud = [
        FanqieCloudProgress(
          bookId: '1',
          itemId: 'new',
          readAtMs: 200,
          totalProgress: 0.5,
        ),
        FanqieCloudProgress(
          bookId: '2',
          itemId: 'old',
          readAtMs: 50,
          totalProgress: 0.1,
        ),
      ];
    final history = _FakeHistory()
      ..records['1'] = {'time': 100, 'chapterId': 'local'}
      ..records['2'] = {'time': 100, 'chapterId': 'local'};
    final sync = FanqieProgressSyncService(cloud: cloud, history: history);

    final result = await sync.pullCloudProgress();
    expect(result.merged, 1);
    expect(history.merges.single['chapterId'], 'new');
    expect(cloud.reads, 1);
  });

  test('cloud progress keeps metadata from the existing local entry', () async {
    final cloud = _FakeCloud()
      ..cloud = [
        FanqieCloudProgress(
          bookId: '1',
          itemId: 'new',
          readAtMs: 200,
          totalProgress: 0.5,
        ),
      ];
    final history = _FakeHistory()
      ..records['1'] = {
        'time': 100,
        'chapterId': 'local',
        'title': '本地书名',
        'cover': 'https://example.com/cover.jpg',
        'author': '本地作者',
      };
    final sync = FanqieProgressSyncService(cloud: cloud, history: history);

    await sync.pullCloudProgress();

    final merged = history.merges.single;
    expect(merged['title'], '本地书名');
    expect(merged['cover'], 'https://example.com/cover.jpg');
    expect(merged['author'], '本地作者');
  });

  test('cloud-only progress uses shelf metadata before book detail', () async {
    final cloud = _FakeCloud()
      ..cloud = [
        FanqieCloudProgress(
          bookId: '1',
          itemId: 'new',
          readAtMs: 200,
          totalProgress: 0.5,
        ),
      ];
    final history = _FakeHistory();
    var detailReads = 0;
    final sync = FanqieProgressSyncService(
      cloud: cloud,
      history: history,
      shelfMetadata: (id) => {
        'title': '书架书名',
        'cover': 'https://example.com/shelf.jpg',
        'author': '书架作者',
      },
      bookMetadataLoader: (id) async {
        detailReads++;
        return {};
      },
    );

    await sync.pullCloudProgress();

    final merged = history.merges.single;
    expect(merged['title'], '书架书名');
    expect(merged['cover'], 'https://example.com/shelf.jpg');
    expect(merged['author'], '书架作者');
    expect(detailReads, 0);
  });

  test('successful pull backfills incomplete existing history once', () async {
    final cloud = _FakeCloud();
    final history = _FakeHistory()
      ..records['1'] = {
        'id': '1',
        'kind': 'book',
        'time': 100,
        'chapterId': 'old',
      }
      ..records['2'] = {
        'id': '2',
        'kind': 'book',
        'title': '完整书名',
        'cover': 'https://example.com/complete.jpg',
        'time': 100,
      };
    var detailReads = 0;
    final sync = FanqieProgressSyncService(
      cloud: cloud,
      history: history,
      bookMetadataLoader: (id) async {
        detailReads++;
        return {
          'data': {
            'book_id': id,
            'book_name': '详情书名',
            'thumb_url': 'https://example.com/detail.jpg',
            'author': '详情作者',
          },
        };
      },
    );

    await sync.pullCloudProgress();

    expect(detailReads, 1);
    expect(history.metadataWrites, hasLength(1));
    expect(history.metadataWrites.single['id'], '1');
    expect(history.metadataWrites.single['title'], '详情书名');
    expect(history.metadataWrites.single['cover'], isNotEmpty);
  });

  test(
    'partial detail metadata is saved without discarding the title',
    () async {
      final cloud = _FakeCloud();
      final history = _FakeHistory()
        ..records['1'] = {
          'id': '1',
          'kind': 'book',
          'time': 100,
          'chapterId': 'cloud-chapter',
        };
      final sync = FanqieProgressSyncService(
        cloud: cloud,
        history: history,
        bookMetadataLoader: (id) async {
          return {
            'data': {'book_id': id, 'book_name': '只有书名'},
          };
        },
      );

      await sync.pullCloudProgress();

      expect(history.metadataWrites.single['title'], '只有书名');
    },
  );

  test(
    'failed detail lookup is not retried by every pull in one session',
    () async {
      final history = _FakeHistory()
        ..records['1'] = {
          'id': '1',
          'kind': 'book',
          'time': 100,
          'chapterId': 'cloud-chapter',
        };
      var detailReads = 0;
      final sync = FanqieProgressSyncService(
        cloud: _FakeCloud(),
        history: history,
        bookMetadataLoader: (id) async {
          detailReads++;
          throw Exception('network');
        },
      );

      await sync.pullCloudProgress();
      await sync.pullCloudProgress();

      expect(detailReads, 1);
    },
  );

  test(
    'failed detail lookup for a new cloud book is not retried immediately',
    () async {
      final cloud = _FakeCloud()
        ..cloud = [
          FanqieCloudProgress(
            bookId: '1',
            itemId: 'new',
            readAtMs: 200,
            totalProgress: 0.5,
          ),
        ];
      var detailReads = 0;
      final sync = FanqieProgressSyncService(
        cloud: cloud,
        history: _FakeHistory(),
        bookMetadataLoader: (id) async {
          detailReads++;
          throw Exception('network');
        },
      );

      await sync.pullCloudProgress();

      expect(detailReads, 1);
    },
  );

  test(
    'partial metadata for a new cloud book is fetched only once per pull',
    () async {
      final cloud = _FakeCloud()
        ..cloud = [
          FanqieCloudProgress(
            bookId: '1',
            itemId: 'new',
            readAtMs: 200,
            totalProgress: 0.5,
          ),
        ];
      var detailReads = 0;
      final sync = FanqieProgressSyncService(
        cloud: cloud,
        history: _FakeHistory(),
        bookMetadataLoader: (id) async {
          detailReads++;
          return {
            'data': {'book_id': id, 'book_name': '只有书名'},
          };
        },
      );

      await sync.pullCloudProgress();

      expect(detailReads, 1);
    },
  );

  test(
    'partial detail response backs off until the app restarts',
    () async {
      final history = _FakeHistory()
        ..records['1'] = {
          'id': '1',
          'kind': 'book',
          'time': 100,
          'chapterId': 'cloud-chapter',
        };
      var detailReads = 0;
      final sync = FanqieProgressSyncService(
        cloud: _FakeCloud(),
        history: history,
        bookMetadataLoader: (id) async {
          detailReads++;
          return {
            'data': {'book_id': id, 'book_name': '只有书名'},
          };
        },
      );

      await sync.pullCloudProgress();
      await sync.pullCloudProgress();

      expect(detailReads, 1);
      expect(history.metadataWrites.single['title'], '只有书名');
    },
  );

  test(
    'placeholder shelf title still allows detail metadata to replace it',
    () async {
      final cloud = _FakeCloud()
        ..cloud = [
          FanqieCloudProgress(
            bookId: '1',
            itemId: 'new',
            readAtMs: 200,
            totalProgress: 0.5,
          ),
        ];
      final history = _FakeHistory();
      final sync = FanqieProgressSyncService(
        cloud: cloud,
        history: history,
        shelfMetadata: (id) => {
          'title': '未知作品',
          'cover': 'https://example.com/shelf.jpg',
        },
        bookMetadataLoader: (id) async {
          return {
            'data': {
              'book_id': id,
              'book_name': '真实书名',
              'thumb_url': 'https://example.com/detail.jpg',
            },
          };
        },
      );

      await sync.pullCloudProgress();

      expect(history.merges.single['title'], '真实书名');
      expect(history.merges.single['cover'], 'https://example.com/shelf.jpg');
    },
  );

  test('ordinary imported history is not swept into detail backfill', () async {
    final history = _FakeHistory()
      ..records['imported'] = {
        'id': 'imported',
        'kind': 'book',
        'time': 100,
        'fanqieImported': true,
      };
    var detailReads = 0;
    final sync = FanqieProgressSyncService(
      cloud: _FakeCloud(),
      history: history,
      bookMetadataLoader: (id) async {
        detailReads++;
        return {};
      },
    );

    await sync.pullCloudProgress();

    expect(detailReads, 0);
    expect(history.metadataWrites, isEmpty);
  });

  test('same timestamp never overwrites local chapter', () async {
    final cloud = _FakeCloud()
      ..cloud = [
        FanqieCloudProgress(
          bookId: '1',
          itemId: 'cloud',
          readAtMs: 100,
          totalProgress: 0.5,
        ),
      ];
    final history = _FakeHistory()
      ..records['1'] = {'time': 100, 'chapterId': 'local'};
    final sync = FanqieProgressSyncService(cloud: cloud, history: history);

    expect((await sync.pullCloudProgress()).merged, 0);
    expect(history.merges, isEmpty);
  });

  test('report is sent once and duplicate progress is coalesced', () async {
    final cloud = _FakeCloud();
    final history = _FakeHistory();
    final sync = FanqieProgressSyncService(
      cloud: cloud,
      history: history,
      reportInterval: Duration.zero,
    );
    final entry = {
      'id': '1',
      'kind': 'book',
      'chapterId': 'c1',
      'progress': 0.25,
      'source': 'fanqie',
    };

    await sync.reportLocalProgress(entry, nowMs: 1000);
    await sync.reportLocalProgress(entry, nowMs: 2000);
    expect(cloud.writes, 1);
    expect(cloud.reports.single['progress_rate'], '0.2500');

    await sync.reportLocalProgress({...entry, 'progress': 0.5}, nowMs: 3000);
    expect(cloud.writes, 2);
  });

  test('local and Shuqi books are never reported', () async {
    final cloud = _FakeCloud();
    final sync = FanqieProgressSyncService(
      cloud: cloud,
      history: _FakeHistory(),
    );

    await sync.reportLocalProgress({
      'id': 'local:1',
      'kind': 'book',
      'source': 'local',
      'chapterId': 'c',
    });
    await sync.reportLocalProgress({
      'id': 'shuqi:1',
      'kind': 'book',
      'source': 'shuqi',
      'chapterId': 'c',
    });
    expect(cloud.writes, 0);
  });

  test('failed report stays pending for a later retry', () async {
    final cloud = _FakeCloud()..writeError = Exception('network');
    final sync = FanqieProgressSyncService(
      cloud: cloud,
      history: _FakeHistory(),
      retryDelay: Duration.zero,
    );
    final entry = {
      'id': '1',
      'kind': 'book',
      'chapterId': 'c1',
      'progress': 0.2,
    };

    await sync.reportLocalProgress(entry, nowMs: 1000);
    expect(sync.hasPendingWrites, isTrue);
    cloud.writeError = null;
    await sync.retryPendingWrites();
    expect(cloud.writes, 2);
    expect(sync.hasPendingWrites, isFalse);
  });

  test(
    'ordinary retries respect failure backoff while explicit flush is immediate',
    () async {
      final cloud = _FakeCloud()..writeError = Exception('network');
      final sync = FanqieProgressSyncService(
        cloud: cloud,
        history: _FakeHistory(),
        retryDelay: const Duration(minutes: 5),
        reportInterval: Duration.zero,
      );
      final entry = {
        'id': '1',
        'kind': 'book',
        'chapterId': 'c1',
        'progress': 0.2,
        'source': 'fanqie',
      };

      await sync.reportLocalProgress(entry, nowMs: 1000);
      expect(cloud.writes, 1);
      cloud.writeError = null;
      await sync.retryPendingWrites();
      expect(cloud.writes, 1);

      await sync.flushPendingProgress();
      expect(cloud.writes, 2);
      expect(sync.hasPendingWrites, isFalse);
    },
  );
}
