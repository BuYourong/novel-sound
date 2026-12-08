import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/hongguo_progress_sync_service.dart';
import 'package:fqapp/services/hongguo_progress_sync_store.dart';
import 'package:hive_ce/hive.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late HongguoProgressSyncStore store;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('fqapp-hg-progress-svc-');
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
    'failed upload survives restart and retries with the original timestamp',
    () async {
      final firstTransport = _Transport()..fail = true;
      final first = HongguoProgressSyncService(
        transport: firstTransport,
        cookie: () => 'cookie-a',
        store: store,
        accountKey: () => 'account-a',
        now: () => DateTime.fromMillisecondsSinceEpoch(1765000000000),
      );
      final entry = _video();

      await first.reportLocalProgress(entry, episodeCount: 91);
      expect(await store.load('account-a'), hasLength(1));

      final reopenedStore = HongguoProgressSyncStore();
      await reopenedStore.init();
      final secondTransport = _Transport();
      final second = HongguoProgressSyncService(
        transport: secondTransport,
        cookie: () => 'cookie-a',
        store: reopenedStore,
        accountKey: () => 'account-a',
        now: () => DateTime.fromMillisecondsSinceEpoch(1766000000000),
      );

      await second.restorePending();
      await second.flushPendingProgress(force: true);

      expect(secondTransport.calls, 1);
      expect(secondTransport.observedAtMs, 1765000000000);
      expect(secondTransport.episodeCount, 91);
      expect(await reopenedStore.load('account-a'), isEmpty);
    },
  );

  test(
    'restoring one account never loads another account pending progress',
    () async {
      await store.save(
        accountKey: 'account-b',
        pending: HongguoProgressPending(
          entry: _video(seriesId: '2001'),
          episodeCount: 91,
          observedAtMs: 1765000000000,
          signature: '2002@12000',
        ),
      );
      final transport = _Transport();
      final service = HongguoProgressSyncService(
        transport: transport,
        cookie: () => 'cookie-a',
        store: store,
        accountKey: () => 'account-a',
      );

      await service.restorePending();
      await service.flushPendingProgress(force: true);

      expect(transport.calls, 0);
      expect(await store.load('account-b'), hasLength(1));
    },
  );

  test(
    'a new observation remains persisted when an old upload succeeds later',
    () async {
      final transport = _SlowTransport();
      final service = HongguoProgressSyncService(
        transport: transport,
        cookie: () => 'cookie-a',
        store: store,
        accountKey: () => 'account-a',
      );

      final first = service.reportLocalProgress(
        _video(position: 10),
        episodeCount: 91,
      );
      await transport.started.future;
      await service.reportLocalProgress(_video(position: 20), episodeCount: 91);
      transport.completeFirst();
      await first;
      await transport.secondStarted.future;

      final rows = await store.load('account-a');
      expect(rows, hasLength(1));
      expect(rows.single.entry['position'], 20);
      transport.completeSecond();
      await Future<void>.delayed(Duration.zero);
    },
  );
}

Map<String, dynamic> _video({String seriesId = '1001', double position = 12}) =>
    {
      'kind': 'manju',
      'source': 'fanqie',
      'seriesId': seriesId,
      'episodeId': '1002',
      'episode': 3,
      'position': position,
      'duration': 60,
    };

class _Transport implements HongguoProgressTransport {
  int calls = 0;
  bool fail = false;
  int? observedAtMs;
  int? episodeCount;

  @override
  Future<void> uploadProgress({
    required String cookie,
    required Map<String, dynamic> entry,
    required int episodeCount,
    required int observedAtMs,
  }) async {
    calls++;
    if (fail) throw StateError('offline');
    this.observedAtMs = observedAtMs;
    this.episodeCount = episodeCount;
  }
}

class _SlowTransport implements HongguoProgressTransport {
  final started = Completer<void>();
  final secondStarted = Completer<void>();
  Completer<void>? firstGate;
  Completer<void>? secondGate;
  int calls = 0;

  void completeFirst() => firstGate?.complete();
  void completeSecond() => secondGate?.complete();

  @override
  Future<void> uploadProgress({
    required String cookie,
    required Map<String, dynamic> entry,
    required int episodeCount,
    required int observedAtMs,
  }) async {
    calls++;
    if (calls == 1) {
      final gate = firstGate = Completer<void>();
      if (!started.isCompleted) started.complete();
      await gate.future;
      return;
    }
    final gate = secondGate = Completer<void>();
    if (!secondStarted.isCompleted) secondStarted.complete();
    await gate.future;
  }
}
