import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/api_client.dart';
import 'package:fqapp/services/hongguo_progress_sync_service.dart';

void main() {
  test(
    'successful upload removes pending and skips identical position',
    () async {
      final transport = _FakeTransport();
      final service = HongguoProgressSyncService(
        transport: transport,
        cookie: () => 'sessionid=secret',
        reportInterval: Duration.zero,
        now: () => DateTime.fromMillisecondsSinceEpoch(1765000000000),
      );
      final entry = _video();

      await service.reportLocalProgress(entry, episodeCount: 30);
      await service.reportLocalProgress(entry, episodeCount: 30);

      expect(transport.calls, 1);
      expect(service.hasPendingWrites, isFalse);
      expect(transport.lastReport!['read_timestamp_ms'], 1765000000000);
    },
  );

  test('legacy manju playback records reach the upload transport', () async {
    final transport = _FakeTransport();
    final service = HongguoProgressSyncService(
      transport: transport,
      cookie: () => 'sessionid=secret',
    );

    await service.reportLocalProgress(
      _video()..['kind'] = 'manju',
      episodeCount: 30,
    );

    expect(transport.calls, 1);
    expect(transport.lastEntry!['kind'], 'manju');
  });

  test(
    'failure keeps latest progress and cooldown prevents retry spam',
    () async {
      final transport = _FakeTransport()..fail = true;
      var now = DateTime.fromMillisecondsSinceEpoch(1765000000000);
      final service = HongguoProgressSyncService(
        transport: transport,
        cookie: () => 'sessionid=secret',
        reportInterval: Duration.zero,
        now: () => now,
      );

      await service.reportLocalProgress(_video(position: 10), episodeCount: 30);
      await service.reportLocalProgress(_video(position: 20), episodeCount: 30);
      expect(transport.calls, 1);
      expect(service.hasPendingWrites, isTrue);

      await service.flushPendingProgress();
      expect(transport.calls, 1);

      now = now.add(const Duration(seconds: 21));
      transport.fail = false;
      await service.flushPendingProgress();
      expect(transport.calls, 2);
      expect(transport.lastEntry!['position'], 20);
      expect(service.hasPendingWrites, isFalse);
    },
  );

  test('first frame heartbeat waits for the report interval', () async {
    final transport = _FakeTransport();
    var now = DateTime.fromMillisecondsSinceEpoch(1765000000000);
    final service = HongguoProgressSyncService(
      transport: transport,
      cookie: () => 'sessionid=secret',
      now: () => now,
    );

    await service.reportLocalProgress(
      _video(position: 73),
      episodeCount: 30,
      force: false,
    );
    now = now.add(const Duration(seconds: 5));
    await service.reportLocalProgress(
      _video(position: 74),
      episodeCount: 30,
      force: false,
    );
    expect(transport.calls, 0);
    expect(service.hasPendingWrites, isTrue);

    now = now.add(const Duration(seconds: 26));
    await service.reportLocalProgress(
      _video(position: 79),
      episodeCount: 30,
      force: false,
    );
    expect(transport.calls, 1);
    expect(transport.lastEntry!['position'], 79);
  });

  test(
    'heartbeat respects interval while explicit flush sends pending',
    () async {
      final transport = _FakeTransport();
      var now = DateTime.fromMillisecondsSinceEpoch(1765000000000);
      final service = HongguoProgressSyncService(
        transport: transport,
        cookie: () => 'sessionid=secret',
        now: () => now,
      );

      await service.reportLocalProgress(_video(position: 10), episodeCount: 30);
      now = now.add(const Duration(seconds: 5));
      await service.reportLocalProgress(
        _video(position: 11),
        episodeCount: 30,
        force: false,
      );
      expect(transport.calls, 1);
      expect(service.hasPendingWrites, isTrue);

      await service.flushPendingProgress(force: true);
      expect(transport.calls, 2);
      expect(transport.lastEntry!['position'], 11);
    },
  );

  test('old response does not remove progress written during flight', () async {
    final transport = _SlowTransport();
    final service = HongguoProgressSyncService(
      transport: transport,
      cookie: () => 'sessionid=secret',
      reportInterval: Duration.zero,
    );

    final first = service.reportLocalProgress(
      _video(position: 10),
      episodeCount: 30,
    );
    await transport.started.future;
    await service.reportLocalProgress(_video(position: 20), episodeCount: 30);
    transport.complete();
    await first;
    await Future<void>.delayed(Duration.zero);

    expect(transport.calls, greaterThanOrEqualTo(2));
    expect(transport.entries.last['position'], 20);
    expect(service.hasPendingWrites, isFalse);
  });

  test(
    'seek back to last sent position replaces pending newer position',
    () async {
      final transport = _FakeTransport()..fail = true;
      final service = HongguoProgressSyncService(
        transport: transport,
        cookie: () => 'sessionid=secret',
        reportInterval: Duration.zero,
      );

      await service.reportLocalProgress(_video(position: 10), episodeCount: 30);
      transport.fail = false;
      await service.reportLocalProgress(
        _video(position: 20),
        episodeCount: 30,
        force: false,
      );
      await service.reportLocalProgress(_video(position: 10), episodeCount: 30);
      await service.flushPendingProgress(force: true);

      expect(transport.calls, 2);
      expect(transport.lastEntry!['position'], 10);
    },
  );

  test(
    'account generation change never reuses the old upload completion',
    () async {
      final transport = _SlowTransport();
      var sessionCookie = 'old-account';
      final service = HongguoProgressSyncService(
        transport: transport,
        cookie: () => sessionCookie,
        reportInterval: Duration.zero,
      );

      final oldReport = service.reportLocalProgress(
        _video(position: 10),
        episodeCount: 30,
      );
      await transport.started.future;
      service.clear();
      sessionCookie = 'new-account';
      await service.reportLocalProgress(_video(position: 20), episodeCount: 30);
      transport.complete();
      await oldReport;
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      expect(transport.calls, 2);
      expect(transport.cookies, ['old-account', 'new-account']);
      expect(transport.entries.last['position'], 20);
      expect(service.hasPendingWrites, isFalse);
    },
  );

  test('login failure stops retries until the session is cleared', () async {
    final transport = _AuthFailureTransport();
    var expirations = 0;
    final service = HongguoProgressSyncService(
      transport: transport,
      cookie: () => 'sessionid=expired',
      reportInterval: Duration.zero,
    );
    service.onAuthExpired = () async {
      expirations++;
    };

    await service.reportLocalProgress(_video(), episodeCount: 30);
    await service.flushPendingProgress(force: true);
    expect(transport.calls, 1);
    expect(expirations, 1);
    expect(service.hasPendingWrites, isTrue);

    await service.flushPendingProgress(force: true);
    expect(transport.calls, 1);

    service.clear();
    await service.reportLocalProgress(_video(), episodeCount: 30);
    expect(transport.calls, 2);
  });

  test(
    'changing episode flushes immediately even inside throttle interval',
    () async {
      final transport = _FakeTransport();
      var now = DateTime.fromMillisecondsSinceEpoch(1765000000000);
      final service = HongguoProgressSyncService(
        transport: transport,
        cookie: () => 'sessionid=secret',
        now: () => now,
      );

      await service.reportLocalProgress(_video(), episodeCount: 30);
      now = now.add(const Duration(seconds: 1));
      await service.reportLocalProgress(
        _video(episodeId: '1003', episode: 4),
        episodeCount: 30,
      );

      expect(transport.calls, 2);
      expect(transport.lastReport!['item_id'], '1003');
      expect(transport.lastReport!['vid_index'], 5);
    },
  );
}

Map<String, dynamic> _video({
  String episodeId = '1002',
  int episode = 3,
  double position = 12,
}) => {
  'kind': 'video',
  'source': 'fanqie',
  'seriesId': '1001',
  'episodeId': episodeId,
  'chapterId': episodeId,
  'episode': episode,
  'position': position,
  'duration': 60.0,
  'time': 1765000000000,
};

class _AuthFailureTransport implements HongguoProgressTransport {
  int calls = 0;

  @override
  Future<void> uploadProgress({
    required String cookie,
    required Map<String, dynamic> entry,
    required int episodeCount,
    required int observedAtMs,
  }) async {
    calls++;
    throw const ApiException('红果登录已失效', upstreamCode: 101108);
  }
}

class _SlowTransport implements HongguoProgressTransport {
  final started = Completer<void>();
  final entries = <Map<String, dynamic>>[];
  final cookies = <String>[];
  Completer<void>? gate;
  int calls = 0;

  void complete() => gate?.complete();

  @override
  Future<void> uploadProgress({
    required String cookie,
    required Map<String, dynamic> entry,
    required int episodeCount,
    required int observedAtMs,
  }) async {
    calls++;
    cookies.add(cookie);
    entries.add(Map<String, dynamic>.from(entry));
    if (calls > 1) return;
    final current = gate = Completer<void>();
    if (!started.isCompleted) started.complete();
    await current.future;
  }
}

class _FakeTransport implements HongguoProgressTransport {
  int calls = 0;
  bool fail = false;
  Map<String, dynamic>? lastEntry;
  Map<String, dynamic>? lastReport;

  @override
  Future<void> uploadProgress({
    required String cookie,
    required Map<String, dynamic> entry,
    required int episodeCount,
    required int observedAtMs,
  }) async {
    calls++;
    if (fail) throw StateError('network unavailable');
    lastEntry = Map<String, dynamic>.from(entry);
    lastReport = hongguoProgressReport(
      entry: entry,
      episodeCount: episodeCount,
      nowMs: 1765000000000,
    );
  }
}
