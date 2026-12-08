import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/api_client.dart';
import 'package:fqapp/services/fanqie_account_session.dart';
import 'package:fqapp/services/hongguo_account_coordinator.dart';
import 'package:fqapp/services/hongguo_progress_sync_service.dart';
import 'package:fqapp/services/platform_channel.dart';
import 'package:fqapp/services/secure_key_storage.dart';

void main() {
  test(
    'login opens the hongguo provider and stores the returned cookie',
    () async {
      final session = HongguoAccountSession(
        storage: InMemorySecureKeyStorage(),
      );
      final channel = _FakeAccountChannel()
        ..loginCookie = 'sessionid=hongguo-secret';
      final coordinator = HongguoAccountCoordinator(
        session: session,
        accountChannel: channel,
        api: _FakeApi(),
        androidOnly: false,
      );

      final error = await coordinator.login();

      expect(error, isNull);
      expect(session.isLoggedIn, isTrue);
      expect(session.cookie, 'sessionid=hongguo-secret');
      expect(channel.loginArguments, {'provider': 'hongguo'});
      expect(coordinator.busy, isFalse);
    },
  );

  test('cancelled login keeps the existing session', () async {
    final session = HongguoAccountSession(storage: InMemorySecureKeyStorage());
    await session.save('sessionid=existing');
    final channel = _FakeAccountChannel()..loginCookie = null;
    final coordinator = HongguoAccountCoordinator(
      session: session,
      accountChannel: channel,
      androidOnly: false,
    );

    final error = await coordinator.login();

    expect(error, isNull);
    expect(session.cookie, 'sessionid=existing');
  });

  test('logout clears only hongguo even when native cleanup fails', () async {
    final storage = InMemorySecureKeyStorage();
    final fanqie = FanqieAccountSession(storage: storage);
    final hongguo = HongguoAccountSession(storage: storage);
    await fanqie.save('sessionid=fanqie-secret');
    await hongguo.save('sessionid=hongguo-secret');
    final channel = _FakeAccountChannel()
      ..clearError = PlatformException(code: 'FAILED');
    final coordinator = HongguoAccountCoordinator(
      session: hongguo,
      accountChannel: channel,
      androidOnly: false,
    );

    await coordinator.logout();

    expect(hongguo.isLoggedIn, isFalse);
    expect(fanqie.isLoggedIn, isTrue);
    expect(channel.clearArguments, {'provider': 'hongguo'});
  });

  test('manju playback uses the same progress write gate as video', () async {
    final session = HongguoAccountSession(storage: InMemorySecureKeyStorage());
    await session.save('sessionid=hongguo-secret');
    final progress = _FakeProgress();
    final coordinator = HongguoAccountCoordinator(
      session: session,
      accountChannel: _FakeAccountChannel(),
      api: _WritableApi(),
      progress: progress,
      androidOnly: false,
    );
    await coordinator.checkCapabilities();

    await coordinator.reportVideoProgress({
      'kind': 'manju',
      'seriesId': '1001',
      'episodeId': '1002',
      'episode': 1,
      'position': 12.0,
      'duration': 60.0,
    }, episodeCount: 30);

    expect(progress.calls, 1);
    expect(progress.lastEntry!['kind'], 'manju');
  });

  test('unsupported platforms do not invoke login', () async {
    final channel = _FakeAccountChannel();
    final coordinator = HongguoAccountCoordinator(
      session: HongguoAccountSession(storage: InMemorySecureKeyStorage()),
      accountChannel: channel,
      androidOnly: true,
      platform: TargetPlatform.windows,
    );

    expect(coordinator.supported, isFalse);
    expect(await coordinator.login(), isNull);
    expect(channel.loginCalls, 0);
  });
}

class _FakeApi extends ApiClient {
  @override
  Future<Map<String, dynamic>> fanqieAccountCapabilities() async => {
    'data': {'hongguo_progress_write': false},
  };
}

class _WritableApi extends _FakeApi {
  @override
  Future<Map<String, dynamic>> fanqieAccountCapabilities() async => {
    'data': {'hongguo_progress_write': true, 'hongguo_history_read': true},
  };
}

class _FakeProgress extends HongguoProgressSyncService {
  _FakeProgress() : super(transport: _NoopTransport(), cookie: () => '');

  int calls = 0;
  Map<String, dynamic>? lastEntry;

  @override
  Future<void> reportLocalProgress(
    Map<String, dynamic> entry, {
    required int episodeCount,
    bool force = true,
  }) async {
    calls++;
    lastEntry = Map<String, dynamic>.from(entry);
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

class _FakeAccountChannel extends AppMethodChannel {
  _FakeAccountChannel() : super('test/hongguo_account');

  String? loginCookie;
  Object? clearError;
  int loginCalls = 0;
  dynamic loginArguments;
  dynamic clearArguments;

  @override
  Future<T?> invokeMethod<T>(String method, [dynamic arguments]) async {
    switch (method) {
      case 'login':
        loginCalls++;
        loginArguments = arguments;
        return loginCookie as T?;
      case 'clearSession':
        clearArguments = arguments;
        if (clearError != null) throw clearError!;
        return null;
      default:
        throw MissingPluginException(method);
    }
  }
}
