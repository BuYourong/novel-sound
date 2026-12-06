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

  @override
  Future<Map<String, dynamic>?> historyEntry(String id) async => records[id];

  @override
  Future<void> mergeCloudProgress(List<Map<String, dynamic>> records) async {
    merges.addAll(records);
    for (final record in records) {
      this.records[record['id'] as String] = record;
    }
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
