import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/api_client.dart';
import 'package:fqapp/services/fanqie_account_session.dart';
import 'package:fqapp/services/hongguo_account_coordinator.dart';
import 'package:fqapp/services/hongguo_history_sync_service.dart';
import 'package:fqapp/services/hongguo_progress_sync_service.dart';
import 'package:fqapp/services/platform_channel.dart';
import 'package:fqapp/services/secure_key_storage.dart';

void main() {
  test('capability network failure degrades without throwing', () async {
    final session = await _loggedInSession();
    final coordinator = HongguoAccountCoordinator(
      session: session,
      api: _FakeApi(capabilitiesError: StateError('network down')),
      accountChannel: _AccountChannel(),
      androidOnly: false,
    );
    addTearDown(coordinator.dispose);

    await coordinator.initialize();
    final result = await coordinator.pullHistory(force: true);

    expect(result, isNull);
    expect(coordinator.canPullHistory, isFalse);
  });

  test('account change during capability check skips stale cookie request', () async {
    final session = await _loggedInSession();
    final capabilities = Completer<Map<String, dynamic>>();
    var pulls = 0;
    final coordinator = HongguoAccountCoordinator(
      session: session,
      api: _FakeApi(capabilitiesFuture: capabilities.future),
      accountChannel: _AccountChannel(),
      androidOnly: false,
      historyLoader: (_) async {
        pulls++;
        return const HongguoHistorySyncResult(total: 0, selected: 0, merged: 0);
      },
    );
    addTearDown(coordinator.dispose);

    final future = coordinator.pullHistory(force: true);
    await Future<void>.delayed(Duration.zero);
    await session.save('sessionid=new-secret');
    capabilities.complete({
      'data': {'hongguo_history_read': true},
    });
    await future;

    expect(pulls, 0);
  });

  test('logout clears local cookie before native session cleanup completes', () async {
    final session = await _loggedInSession();
    final clearStarted = Completer<void>();
    final allowClear = Completer<void>();
    final coordinator = HongguoAccountCoordinator(
      session: session,
      api: _FakeApi(),
      accountChannel: _BlockingClearChannel(clearStarted, allowClear),
      androidOnly: false,
    );
    addTearDown(coordinator.dispose);

    final logout = coordinator.logout();
    await clearStarted.future;

    expect(session.isLoggedIn, isFalse);
    allowClear.complete();
    await logout;
  });

  test('initialize pulls cloud history when read capability is supported', () async {
    final storage = InMemorySecureKeyStorage();
    final session = HongguoAccountSession(storage: storage);
    await session.save('sessionid=secret');
    final api = _FakeApi(
      capabilities: {
        'data': {
          'hongguo_history_read': true,
          'hongguo_progress_write': false,
        },
      },
    );
    var pulls = 0;
    final coordinator = HongguoAccountCoordinator(
      session: session,
      api: api,
      accountChannel: _AccountChannel(),
      androidOnly: false,
      historyLoader: (cookie) async {
        pulls++;
        return const HongguoHistorySyncResult(
          total: 1,
          selected: 1,
          merged: 1,
        );
      },
    );
    addTearDown(coordinator.dispose);

    await coordinator.initialize();

    expect(pulls, 1);
    expect(coordinator.lastHistoryResult?.merged, 1);
  });

  test('concurrent history pulls share the same in-flight request', () async {
    final session = await _loggedInSession();
    final api = _FakeApi(
      capabilities: {
        'data': {'hongguo_history_read': true},
      },
    );
    final started = Completer<void>();
    final gate = Completer<HongguoHistorySyncResult>();
    var pulls = 0;
    final coordinator = HongguoAccountCoordinator(
      session: session,
      api: api,
      accountChannel: _AccountChannel(),
      androidOnly: false,
      historyLoader: (cookie) {
        pulls++;
        if (pulls == 1) {
          started.complete();
          return gate.future;
        }
        return Future.value(
          const HongguoHistorySyncResult(total: 0, selected: 0, merged: 0),
        );
      },
    );
    addTearDown(coordinator.dispose);

    final initialization = coordinator.initialize();
    await started.future;
    final manual = coordinator.pullHistory(force: true);
    gate.complete(
      const HongguoHistorySyncResult(total: 1, selected: 1, merged: 1),
    );
    await initialization;
    await manual;

    expect(pulls, 1);
  });

  test('login immediately pulls history after refreshing capabilities', () async {
    final session = HongguoAccountSession(
      storage: InMemorySecureKeyStorage(),
    );
    final channel = _LoginAccountChannel();
    var pulls = 0;
    final coordinator = HongguoAccountCoordinator(
      session: session,
      api: _FakeApi(
        capabilities: {
          'data': {'hongguo_history_read': true},
        },
      ),
      accountChannel: channel,
      androidOnly: false,
      historyLoader: (cookie) async {
        pulls++;
        return const HongguoHistorySyncResult(total: 0, selected: 0, merged: 0);
      },
    );
    addTearDown(coordinator.dispose);

    await coordinator.login();

    expect(session.isLoggedIn, isTrue);
    expect(pulls, 1);
  });

  test('expired history session clears only hongguo login', () async {
    final storage = InMemorySecureKeyStorage();
    final fanqie = FanqieAccountSession(storage: storage);
    final hongguo = HongguoAccountSession(storage: storage);
    await fanqie.save('sessionid=fanqie-secret');
    await hongguo.save('sessionid=hongguo-secret');
    final coordinator = HongguoAccountCoordinator(
      session: hongguo,
      api: _FakeApi(
        capabilities: {
          'data': {'hongguo_history_read': true},
        },
      ),
      accountChannel: _AccountChannel(),
      androidOnly: false,
      historyLoader: (_) async {
        throw const HongguoHistoryException(
          '红果登录已失效，请重新登录',
          authExpired: true,
        );
      },
    );
    addTearDown(coordinator.dispose);
    await coordinator.checkCapabilities();

    final result = await coordinator.pullHistory(force: true);

    expect(result, isNull);
    expect(hongguo.isLoggedIn, isFalse);
    expect(fanqie.isLoggedIn, isTrue);
  });

  test(
    'write capability false prevents all uploads even when logged in',
    () async {
      final storage = InMemorySecureKeyStorage();
      final session = HongguoAccountSession(storage: storage);
      await session.save('sessionid=secret');
      final api = _FakeApi(
        capabilities: {
          'data': {'hongguo_progress_write': false},
        },
      );
      final progress = _FakeProgress();
      final coordinator = HongguoAccountCoordinator(
        session: session,
        api: api,
        accountChannel: _AccountChannel(),
        progress: progress,
        androidOnly: false,
      );
      addTearDown(coordinator.dispose);
      await coordinator.initialize();

      await coordinator.reportVideoProgress(_video(), episodeCount: 30);

      expect(coordinator.canWrite, isFalse);
      expect(progress.reports, 0);
    },
  );

  test('upload login failure clears only the hongguo session', () async {
    final storage = InMemorySecureKeyStorage();
    final fanqie = FanqieAccountSession(storage: storage);
    final hongguo = HongguoAccountSession(storage: storage);
    await fanqie.save('sessionid=fanqie-secret');
    await hongguo.save('sessionid=hongguo-secret');
    final channel = _AccountChannel();
    final coordinator = HongguoAccountCoordinator(
      session: hongguo,
      api: _ExpiredApi(),
      accountChannel: channel,
      androidOnly: false,
    );
    addTearDown(coordinator.dispose);
    await coordinator.initialize();

    await coordinator.reportVideoProgress(_video(), episodeCount: 30);

    expect(hongguo.isLoggedIn, isFalse);
    expect(fanqie.isLoggedIn, isTrue);
    expect(coordinator.lastError, contains('重新登录'));
  });

  test(
    'enabled capability reports short dramas and logout clears queue',
    () async {
      final storage = InMemorySecureKeyStorage();
      final session = HongguoAccountSession(storage: storage);
      await session.save('sessionid=secret');
      final api = _FakeApi(
        capabilities: {
          'data': {'hongguo_progress_write': true},
        },
      );
      final progress = _FakeProgress();
      final channel = _AccountChannel();
      final coordinator = HongguoAccountCoordinator(
        session: session,
        api: api,
        accountChannel: channel,
        progress: progress,
        androidOnly: false,
      );
      addTearDown(coordinator.dispose);
      await coordinator.initialize();

      await coordinator.reportVideoProgress(_video(), episodeCount: 30);
      await coordinator.reportVideoProgress(
        _video()..['kind'] = 'manju',
        episodeCount: 30,
      );
      await coordinator.reportVideoProgress({'kind': 'book'}, episodeCount: 0);
      expect(coordinator.canWrite, isTrue);
      expect(progress.reports, 2);

      await coordinator.logout();
      expect(progress.clears, greaterThan(0));
      expect(coordinator.canWrite, isFalse);
    },
  );
}

Future<HongguoAccountSession> _loggedInSession() async {
  final session = HongguoAccountSession(
    storage: InMemorySecureKeyStorage(),
  );
  await session.save('sessionid=secret');
  return session;
}

Map<String, dynamic> _video() => {
  'kind': 'video',
  'source': 'fanqie',
  'seriesId': '1001',
  'episodeId': '1002',
  'episode': 3,
  'position': 12.0,
  'duration': 60.0,
  'time': 1765000000000,
};

class _FakeApi extends ApiClient {
  _FakeApi({
    this.capabilities = const {},
    this.capabilitiesError,
    this.capabilitiesFuture,
  });

  final Map<String, dynamic> capabilities;
  final Object? capabilitiesError;
  final Future<Map<String, dynamic>>? capabilitiesFuture;

  @override
  Future<Map<String, dynamic>> fanqieAccountCapabilities() {
    if (capabilitiesFuture != null) return capabilitiesFuture!;
    if (capabilitiesError != null) return Future.error(capabilitiesError!);
    return Future.value(capabilities);
  }
}

class _BlockingClearChannel extends _AccountChannel {
  _BlockingClearChannel(this.started, this.allowClear);

  final Completer<void> started;
  final Completer<void> allowClear;

  @override
  Future<T?> invokeMethod<T>(String method, [dynamic arguments]) async {
    if (method == 'clearSession') {
      started.complete();
      await allowClear.future;
    }
    return null;
  }
}

class _ExpiredApi extends _FakeApi {
  _ExpiredApi()
    : super(
        capabilities: {
          'data': {'hongguo_progress_write': true},
        },
      );

  @override
  Future<void> hongguoUploadProgress({
    required String cookie,
    required Map<String, dynamic> report,
  }) async {
    throw const ApiException('红果登录已失效', upstreamCode: 101108);
  }
}

class _FakeProgress extends HongguoProgressSyncService {
  _FakeProgress() : super(transport: _NoopTransport(), cookie: () => '');

  int reports = 0;
  int clears = 0;

  @override
  Future<void> reportLocalProgress(
    Map<String, dynamic> entry, {
    required int episodeCount,
    bool force = true,
  }) async {
    reports++;
  }

  @override
  void clear() {
    clears++;
    super.clear();
  }
}

class _NoopTransport implements HongguoProgressTransport {
  @override
  Future<void> uploadProgress({
    required String cookie,
    required Map<String, dynamic> entry,
    required int episodeCount,
    required int observedAtMs,
  }) async {}
}

class _AccountChannel extends AppMethodChannel {
  _AccountChannel() : super('test/hongguo_sync_coordinator');

  @override
  Future<T?> invokeMethod<T>(String method, [dynamic arguments]) async => null;
}

class _LoginAccountChannel extends _AccountChannel {
  @override
  Future<T?> invokeMethod<T>(String method, [dynamic arguments]) async {
    if (method == 'login') return 'sessionid=hongguo-secret' as T;
    return null;
  }
}
