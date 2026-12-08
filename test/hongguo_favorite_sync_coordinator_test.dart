import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:fqapp/models/series_detail.dart';
import 'package:fqapp/services/api_client.dart';
import 'package:fqapp/services/fanqie_account_session.dart';
import 'package:fqapp/services/hongguo_favorite_sync_coordinator.dart';
import 'package:fqapp/services/hongguo_favorite_sync_service.dart';
import 'package:fqapp/services/hongguo_favorite_sync_store.dart';
import 'package:fqapp/services/library_store.dart';
import 'package:fqapp/services/secure_key_storage.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late HongguoFavoriteSyncStore store;
  late HongguoAccountSession session;
  late _FakeFavoritesApi api;
  late List<String> merged;
  late Set<String> removedLocally;
  late List<(String, bool)> writes;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('fqapp-hg-fav-coord-');
    Hive.init(directory.path);
    store = HongguoFavoriteSyncStore();
    await store.init();
    session = HongguoAccountSession(storage: InMemorySecureKeyStorage());
    await session.save('sessionid=account-a');
    api = _FakeFavoritesApi();
    merged = [];
    removedLocally = {};
    writes = [];
  });

  tearDown(() async {
    await Hive.close();
    try {
      await directory.delete(recursive: true);
    } catch (_) {
      // 临时目录清理失败不影响测试结论。
    }
  });

  HongguoFavoriteSyncCoordinator buildCoordinator({
    Future<void> Function(String cookie, String seriesId, bool collected)?
    update,
  }) {
    return HongguoFavoriteSyncCoordinator(
      session: session,
      store: store,
      service: HongguoFavoriteSyncService(
        api: api,
        readLocal: () async => const {},
        merge: (favorites) async {
          merged.addAll(favorites.map((item) => item.seriesId));
          return HongguoFavoriteMergeResult(
            addedOrUpdated: favorites.length,
            skipped: 0,
          );
        },
        detail: (id) async => SeriesDetail(seriesId: id, title: '剧名 $id'),
      ),
      updateFavorite:
          update ??
          (cookie, id, collected) async {
            writes.add((id, collected));
            if (collected) {
              api.ids.add(id);
            } else if (!api.ignoreDeleteWrites) {
              api.ids.remove(id);
            }
          },
      removeCloudLocalFavorites: (ids) async {
        removedLocally.addAll(ids);
        return ids.length;
      },
    )..writeSupported = true;
  }

  Future<void> baseline(Set<String> ids) async {
    await store.saveCloudSnapshot(
      accountKey: HongguoFavoriteSyncCoordinator.accountKeyForCookie(
        session.cookie!,
      ),
      cloudIds: ids,
      complete: true,
    );
    api.ids.addAll(ids);
  }

  test('logged-out changes are never queued for a later account', () async {
    await session.clear();
    final coordinator = buildCoordinator();

    await coordinator.recordUserChange('1001', true);

    expect(coordinator.accountKey, isNull);
    expect(await coordinator.sync(force: true), isNull);
  });

  test(
    'changing cookie isolates pending operations and memory guards',
    () async {
      await baseline({});
      final coordinator = buildCoordinator();
      await coordinator.recordUserChange('1001', true);
      final oldKey = coordinator.accountKey!;

      await session.save('sessionid=account-b');
      coordinator.resetAccount();
      await coordinator.recordUserChange('1002', false);

      expect((await store.load(oldKey)).pending, contains('1001'));
      expect(
        (await store.load(coordinator.accountKey!)).pending,
        contains('1002'),
      );
      expect(coordinator.accountKey, isNot(oldKey));
    },
  );

  test(
    'pending add is uploaded and cleared only after cloud read confirms it',
    () async {
      await baseline({});
      final coordinator = buildCoordinator();
      await coordinator.recordUserChange('1001', true);

      final result = await coordinator.sync(force: true);
      final state = await store.load(coordinator.accountKey!);

      expect(writes, [('1001', true)]);
      expect(merged, ['1001']);
      expect(state.pending, isEmpty);
      expect(state.cloudBaseline, {'1001'});
      expect(result?.uploaded, 1);
    },
  );

  test(
    'pending delete survives until complete cloud list no longer contains it',
    () async {
      await baseline({'1001'});
      final coordinator = buildCoordinator();
      await coordinator.recordUserChange('1001', false);

      await coordinator.sync(force: true);
      var state = await store.load(coordinator.accountKey!);
      expect(state.pending, isEmpty);
      expect(state.cloudBaseline, isEmpty);

      api.ids.add('1001');
      api.ignoreDeleteWrites = true;
      await store.saveCloudSnapshot(
        accountKey: coordinator.accountKey!,
        cloudIds: {'1001'},
        complete: true,
      );
      await coordinator.recordUserChange('1001', false);
      await coordinator.sync(force: true);
      state = await store.load(coordinator.accountKey!);
      expect(state.pending['1001']?.collected, isFalse);
    },
  );

  test(
    'cloud deletion removes only previous baseline entries without local changes',
    () async {
      await baseline({'1001', '1002'});
      api.ids.remove('1001');
      final coordinator = buildCoordinator();

      final result = await coordinator.sync(force: true);

      expect(removedLocally, {'1001'});
      expect(result?.removedByCloud, 1);
      expect(merged, ['1002']);
    },
  );

  test('undo during an in-flight add keeps the newer delete pending', () async {
    await baseline({});
    final requestStarted = Completer<void>();
    final allowResponse = Completer<void>();
    final coordinator = buildCoordinator(
      update: (cookie, id, collected) async {
        writes.add((id, collected));
        api.ids.add(id);
        requestStarted.complete();
        await allowResponse.future;
      },
    );
    await coordinator.recordUserChange('1001', true);

    final future = coordinator.sync(force: true);
    await requestStarted.future;
    await coordinator.recordUserChange('1001', false);
    allowResponse.complete();
    await future;

    final state = await store.load(coordinator.accountKey!);
    expect(state.pending['1001']?.collected, isFalse);
    expect(merged, isNot(contains('1001')));
  });

  test('delete during cloud read is not overwritten by stale merge state', () async {
    await baseline({'1001'});
    final readStarted = Completer<void>();
    final allowRead = Completer<void>();
    final coordinator = buildCoordinator();
    final originalApi = api;
    coordinator.service.api = _BlockingReadApi(
      originalApi,
      readStarted,
      allowRead,
    );

    final future = coordinator.sync(force: true);
    await readStarted.future;
    await coordinator.recordUserChange('1001', false);
    allowRead.complete();
    await future;

    expect(merged, isNot(contains('1001')));
    final state = await store.load(coordinator.accountKey!);
    expect(state.pending['1001']?.collected, isFalse);
  });

  test(
    'uncertain delete is reconciled by read without a blind second write',
    () async {
      await baseline({'1001'});
      final coordinator = buildCoordinator(
        update: (cookie, id, collected) async {
          writes.add((id, collected));
          api.ids.remove(id);
          throw ApiException('结果不确定', statusCode: 502);
        },
      );
      await coordinator.recordUserChange('1001', false);

      await coordinator.sync(force: true);

      expect(writes, [('1001', false)]);
      final state = await store.load(coordinator.accountKey!);
      expect(state.pending, isEmpty);
    },
  );

  test('uncertain add is read once before a later retry', () async {
    await baseline({});
    var failWrite = true;
    var readCount = 0;
    final coordinator = buildCoordinator(
      update: (cookie, id, collected) async {
        writes.add((id, collected));
        if (failWrite) throw ApiException('结果不确定', statusCode: 502);
        api.ids.add(id);
      },
    );
    coordinator.service.api = _CountingFavoritesApi(api, () => readCount++);
    await coordinator.recordUserChange('1001', true);

    await coordinator.sync(force: true);
    expect(readCount, 1);
    expect(writes, [('1001', true)]);
    var state = await store.load(coordinator.accountKey!);
    expect(state.pending['1001']?.writeAttempted, isFalse);

    failWrite = false;
    await coordinator.sync(force: true);
    expect(readCount, 2);
    expect(writes, [('1001', true), ('1001', true)]);
    state = await store.load(coordinator.accountKey!);
    expect(state.pending, isEmpty);
  });
}

class _BlockingReadApi implements HongguoFavoritesApi {
  _BlockingReadApi(this.delegate, this.started, this.allow);

  final HongguoFavoritesApi delegate;
  final Completer<void> started;
  final Completer<void> allow;

  @override
  Future<Map<String, dynamic>> hongguoFavorites({
    required String cookie,
    String targetUserId = '',
  }) async {
    started.complete();
    await allow.future;
    return delegate.hongguoFavorites(cookie: cookie);
  }
}

class _CountingFavoritesApi implements HongguoFavoritesApi {
  _CountingFavoritesApi(this.delegate, this.onRead);

  final HongguoFavoritesApi delegate;
  final void Function() onRead;

  @override
  Future<Map<String, dynamic>> hongguoFavorites({
    required String cookie,
    String targetUserId = '',
  }) {
    onRead();
    return delegate.hongguoFavorites(cookie: cookie);
  }
}

class _FakeFavoritesApi implements HongguoFavoritesApi {
  final Set<String> ids = {};
  bool ignoreDeleteWrites = false;

  @override
  Future<Map<String, dynamic>> hongguoFavorites({
    required String cookie,
    String targetUserId = '',
  }) async {
    return {
      'code': 0,
      'payload': {
        'code': 0,
        'data': {
          'video_shelf_info': [
            for (final id in ids) {'series_id': id, 'series_title': '剧名 $id'},
          ],
        },
      },
    };
  }
}
