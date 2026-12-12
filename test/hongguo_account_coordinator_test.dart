import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:fqapp/services/api_client.dart';
import 'package:fqapp/services/fanqie_account_session.dart';
import 'package:fqapp/services/hongguo_account_coordinator.dart';
import 'package:fqapp/services/hongguo_progress_sync_service.dart';
import 'package:fqapp/services/library_store.dart';
import 'package:fqapp/services/platform_channel.dart';
import 'package:fqapp/services/secure_key_storage.dart';

void main() {
  test(
    'default history details preserve the outage breaker through ApiClient',
    () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      SharedPreferences.setMockInitialValues({});
      final hiveDirectory = await Directory.systemTemp.createTemp(
        'fqapp-hongguo-history-outage-',
      );
      Hive.init(hiveDirectory.path);
      await LibraryStore.instance.init();
      addTearDown(() async {
        await Hive.close();
        try {
          await hiveDirectory.delete(recursive: true);
        } on FileSystemException {
          // Windows 可能延迟释放 Hive 文件句柄，系统临时目录可由系统清理。
        }
      });

      final requests = <http.Request>[];
      final httpClient = MockClient((request) async {
        requests.add(request);
        if (request.url.path == '/api/v1/account/fanqie/capabilities') {
          return _jsonResponse({
            'data': {
              'hongguo_history_read': true,
              'hongguo_progress_write': true,
            },
          });
        }
        if (request.url.path == '/api/v1/account/hongguo/history') {
          return _jsonResponse({
            'code': 0,
            'payload': {
              'code': 0,
              'data': {
                'video_data': [
                  _cloudHistoryRow('7001', 1765000000000),
                  _cloudHistoryRow('7002', 1765000001000),
                ],
              },
            },
          });
        }
        if (request.url.path.startsWith('/api/v1/series/')) {
          return http.Response('main core unavailable', 503);
        }
        return http.Response('unexpected route', 404);
      });
      addTearDown(httpClient.close);
      final api = ApiClient(
        client: httpClient,
        baseUrl: 'http://127.0.0.1:18921',
      );
      final session = HongguoAccountSession(
        storage: InMemorySecureKeyStorage(),
      );
      await session.save('sessionid=hongguo-secret');
      final coordinator = HongguoAccountCoordinator(
        session: session,
        accountChannel: _FakeAccountChannel(),
        api: api,
        androidOnly: false,
      );
      addTearDown(coordinator.dispose);

      final result = await coordinator.pullHistory(force: true);

      final detailRequests = requests
          .where((request) => request.url.path.startsWith('/api/v1/series/'))
          .length;
      expect(detailRequests, 1);
      expect(result?.merged, 2);
    },
  );

  test(
    'both production metadata loaders surface detail failures for outage braking',
    () {
      // 直接注入同步服务会绕过 ApiClient 的默认异常转换，无法覆盖这个接线点。
      final source = File(
        'lib/services/hongguo_account_coordinator.dart',
      ).readAsStringSync();
      final matches = RegExp(
        r'detail: \(id\) => _api\.seriesDetail\(id(, strict: true)?\)',
      ).allMatches(source).toList();
      expect(matches, hasLength(2));
      expect(
        matches.every((match) => match.group(1) == ', strict: true'),
        isTrue,
      );
    },
  );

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

  test('repeated initialization shares one capability query', () async {
    final api = _FakeApi();
    final coordinator = HongguoAccountCoordinator(
      session: HongguoAccountSession(storage: InMemorySecureKeyStorage()),
      accountChannel: _FakeAccountChannel(),
      api: api,
      androidOnly: false,
    );

    await Future.wait([coordinator.initialize(), coordinator.initialize()]);
    await coordinator.initialize();

    expect(api.capabilityCalls, 1);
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
      platform: TargetPlatform.linux,
    );

    expect(coordinator.supported, isFalse);
    expect(await coordinator.login(), isNull);
    expect(channel.loginCalls, 0);
  });
}

http.Response _jsonResponse(Map<String, dynamic> body) => http.Response.bytes(
  utf8.encode(jsonEncode(body)),
  200,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

Map<String, dynamic> _cloudHistoryRow(String seriesId, int timestampMs) => {
  'series_id': seriesId,
  'vid': '900$seriesId',
  'vid_index': 4,
  'current_play_time': 12000,
  'current_total_time': 60000,
  'last_watch_time': timestampMs ~/ 1000,
  'episode_count': 30,
};

class _FakeApi extends ApiClient {
  int capabilityCalls = 0;

  @override
  Future<Map<String, dynamic>> fanqieAccountCapabilities() async {
    capabilityCalls++;
    return {
      'data': {'hongguo_progress_write': false},
    };
  }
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
