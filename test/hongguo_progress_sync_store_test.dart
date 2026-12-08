import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/hongguo_progress_sync_store.dart';
import 'package:hive_ce/hive.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late HongguoProgressSyncStore store;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('fqapp-hg-progress-');
    Hive.init(directory.path);
    store = HongguoProgressSyncStore();
    await store.init();
  });

  tearDown(() async {
    await Hive.close();
    try {
      await directory.delete(recursive: true);
    } catch (_) {
      // 临时目录清理失败不影响测试结论。
    }
  });

  test(
    'pending progress survives reopen and replaces the same episode series',
    () async {
      await store.save(
        accountKey: 'account-a',
        pending: _pending(position: 10, observedAtMs: 100),
      );
      await store.save(
        accountKey: 'account-a',
        pending: _pending(position: 20, observedAtMs: 200),
      );

      final reopened = HongguoProgressSyncStore();
      await reopened.init();
      final rows = await reopened.load('account-a');

      expect(rows, hasLength(1));
      expect(rows.single.entry['position'], 20);
      expect(rows.single.episodeCount, 91);
      expect(rows.single.observedAtMs, 200);
    },
  );

  test('removal only deletes the matching observation and account', () async {
    await store.save(
      accountKey: 'account-a',
      pending: _pending(position: 10, observedAtMs: 100),
    );

    await store.remove(
      accountKey: 'account-a',
      seriesId: '1001',
      observedAtMs: 99,
    );
    expect(await store.load('account-a'), hasLength(1));

    await store.remove(
      accountKey: 'account-b',
      seriesId: '1001',
      observedAtMs: 100,
    );
    expect(await store.load('account-a'), hasLength(1));

    await store.remove(
      accountKey: 'account-a',
      seriesId: '1001',
      observedAtMs: 100,
    );
    expect(await store.load('account-a'), isEmpty);
  });

  test('accounts keep independent pending progress', () async {
    await store.save(
      accountKey: 'account-a',
      pending: _pending(position: 10, observedAtMs: 100),
    );
    await store.save(
      accountKey: 'account-b',
      pending: _pending(seriesId: '2001', position: 30, observedAtMs: 300),
    );

    final rowsA = await store.load('account-a');
    final rowsB = await store.load('account-b');

    expect(rowsA.single.seriesId, '1001');
    expect(rowsB.single.seriesId, '2001');
  });

  test(
    'malformed persisted rows are ignored without deleting valid rows',
    () async {
      final box = await Hive.openBox(HongguoProgressSyncStore.boxName);
      await box.put('account:account-a', {
        '1001': 'broken',
        '2001': {
          'entry': {
            'kind': 'video',
            'source': 'fanqie',
            'seriesId': '2001',
            'episodeId': '2002',
            'episode': 2,
            'position': 12.0,
            'duration': 60.0,
          },
          'episodeCount': 91,
          'observedAtMs': 300,
          'signature': '2002@12000',
        },
      });

      final rows = await store.load('account-a');

      expect(rows, hasLength(1));
      expect(rows.single.seriesId, '2001');
    },
  );
}

HongguoProgressPending _pending({
  String seriesId = '1001',
  double position = 12,
  required int observedAtMs,
}) {
  return HongguoProgressPending(
    entry: {
      'kind': 'video',
      'source': 'fanqie',
      'seriesId': seriesId,
      'episodeId': '1002',
      'episode': 3,
      'position': position,
      'duration': 60.0,
      'title': '不应持久化的标题',
    },
    episodeCount: 91,
    observedAtMs: observedAtMs,
    signature: '1002@${(position * 1000).round()}',
  );
}
