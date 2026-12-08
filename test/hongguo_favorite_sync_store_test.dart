import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:fqapp/services/hongguo_favorite_sync_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late HongguoFavoriteSyncStore store;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('fqapp-hg-fav-queue-');
    Hive.init(directory.path);
    store = HongguoFavoriteSyncStore();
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
    'local deletion survives reopen and can be cancelled by undo add',
    () async {
      await store.recordUserChange(
        accountKey: 'account-a',
        seriesId: '1001',
        collected: false,
        nowMs: 10,
      );

      final reopened = HongguoFavoriteSyncStore();
      await reopened.init();
      var state = await reopened.load('account-a');
      expect(state.pending['1001']!.seriesId, '1001');
      expect(state.pending['1001']!.collected, isFalse);

      await reopened.recordUserChange(
        accountKey: 'account-a',
        seriesId: '1001',
        collected: true,
        nowMs: 20,
      );
      state = await reopened.load('account-a');
      expect(state.pending['1001']!.collected, isTrue);
      expect(state.pending['1001']!.revision, 2);
    },
  );

  test(
    'deleting a local-only item without an uncertain add needs no upload',
    () async {
      await store.saveCloudSnapshot(
        accountKey: 'account-a',
        cloudIds: {},
        complete: true,
      );
      await store.recordUserChange(
        accountKey: 'account-a',
        seriesId: '2001',
        collected: false,
        nowMs: 10,
      );

      final state = await store.load('account-a');
      expect(state.pending, isNot(contains('2001')));
    },
  );

  test('accounts keep independent baselines and pending operations', () async {
    await store.saveCloudSnapshot(
      accountKey: 'account-a',
      cloudIds: {'1001'},
      complete: true,
    );
    await store.recordUserChange(
      accountKey: 'account-a',
      seriesId: '1001',
      collected: false,
      nowMs: 10,
    );

    final stateB = await store.load('account-b');
    final stateA = await store.load('account-a');

    expect(stateB.hasBaseline, isFalse);
    expect(stateB.pending, isEmpty);
    expect(stateA.cloudBaseline, {'1001'});
    expect(stateA.pending, contains('1001'));
  });

  test(
    'complete cloud snapshot confirms only matching desired operations',
    () async {
      await store.recordUserChange(
        accountKey: 'account-a',
        seriesId: '1001',
        collected: true,
        nowMs: 10,
      );
      await store.recordUserChange(
        accountKey: 'account-a',
        seriesId: '1002',
        collected: false,
        nowMs: 11,
      );

      await store.saveCloudSnapshot(
        accountKey: 'account-a',
        cloudIds: {'1001'},
        complete: true,
      );
      final state = await store.load('account-a');

      expect(state.cloudBaseline, {'1001'});
      expect(state.pending, isNot(contains('1001')));
      expect(state.pending['1002']?.collected, isFalse);
    },
  );

  test(
    'cloud deletion removes only unchanged entries from the previous baseline',
    () async {
      await store.saveCloudSnapshot(
        accountKey: 'account-a',
        cloudIds: {'1001', '1002', '1003'},
        complete: true,
      );
      await store.recordUserChange(
        accountKey: 'account-a',
        seriesId: '1003',
        collected: true,
        nowMs: 10,
      );
      final state = await store.load('account-a');

      final removals = HongguoFavoriteSyncStore.cloudDeletionRemovals(
        state: state,
        cloudIds: {'1002'},
      );

      expect(removals, {'1001'});
    },
  );

  test(
    'first snapshot imports without deleting local-only favorites',
    () async {
      final state = await store.load('account-a');
      final removals = HongguoFavoriteSyncStore.cloudDeletionRemovals(
        state: state,
        cloudIds: {},
      );

      expect(removals, isEmpty);
    },
  );

  test(
    'concurrent snapshot and user writes preserve the newest revision',
    () async {
      await store.saveCloudSnapshot(
        accountKey: 'account-a',
        cloudIds: {'1001'},
        complete: true,
      );

      await Future.wait([
        store.recordUserChange(
          accountKey: 'account-a',
          seriesId: '1001',
          collected: false,
          nowMs: 10,
        ),
        store.saveCloudSnapshot(
          accountKey: 'account-a',
          cloudIds: {'1001'},
          complete: true,
        ),
        store.recordUserChange(
          accountKey: 'account-a',
          seriesId: '1001',
          collected: true,
          nowMs: 20,
        ),
      ]);

      final state = await store.load('account-a');
      expect(state.pending['1001']?.revision, 2);
      expect(state.pending['1001']?.collected, isTrue);
    },
  );

  test(
    'incomplete page never replaces baseline or confirms deletion by absence',
    () async {
      await store.saveCloudSnapshot(
        accountKey: 'account-a',
        cloudIds: {'1001', '1002'},
        complete: true,
      );
      await store.recordUserChange(
        accountKey: 'account-a',
        seriesId: '1002',
        collected: false,
        nowMs: 10,
      );

      await store.saveCloudSnapshot(
        accountKey: 'account-a',
        cloudIds: {'1001'},
        complete: false,
      );
      final state = await store.load('account-a');

      expect(state.cloudBaseline, {'1001', '1002'});
      expect(state.pending, contains('1002'));
      expect(state.hasBaseline, isTrue);
    },
  );
}
