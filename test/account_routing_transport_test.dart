import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/account_core_service.dart';
import 'package:fqapp/services/backend_transport.dart';
import 'package:fqapp/services/secure_key_provider.dart';

void main() {
  test('only account API paths are routed to the account component', () {
    expect(
      AccountCoreService.handlesUri(
        Uri.parse('http://127.0.0.1:18921/api/v1/account/fanqie/progress'),
      ),
      isTrue,
    );
    expect(
      AccountCoreService.handlesUri(
        Uri.parse('http://127.0.0.1:18921/api/v1/accounting/other'),
      ),
      isFalse,
    );
    expect(
      AccountCoreService.handlesUri(
        Uri.parse('http://127.0.0.1:18921/api/v1/search?query=account'),
      ),
      isFalse,
    );
  });

  test('ordinary requests keep using the primary transport', () async {
    final primary = _RecordingTransport('primary');
    final accounts = AccountCoreService();
    final routing = AccountRoutingTransport(
      primary: primary,
      accounts: accounts,
    );

    await routing.send(
      'GET',
      Uri.parse('http://127.0.0.1:18921/api/v1/search'),
    );

    expect(primary.paths, ['/api/v1/search']);
  });

  test('account requests use the independent transport when ready', () async {
    final primary = _RecordingTransport('primary');
    final accountBackend = _RecordingTransport(
      'account',
      baseUrl: 'http://127.0.0.1:19001',
    );
    final accounts = AccountCoreService()..transportForTest = accountBackend;
    final routing = AccountRoutingTransport(
      primary: primary,
      accounts: accounts,
    );

    final response = await routing.send(
      'POST',
      Uri.parse('http://127.0.0.1:18921/api/v1/account/fanqie/digg'),
      body: Uint8List.fromList([1]),
    );

    expect(response.statusCode, 200);
    expect(primary.paths, isEmpty);
    expect(accountBackend.paths, ['/api/v1/account/fanqie/digg']);
    expect(accountBackend.authorities, ['127.0.0.1:19001']);
  });

  test(
    'stop waits for an in-flight start before closing the transport',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final storage = _BlockingKeyStorage();
      final accounts = AccountCoreService(
        keys: SecureKeyProvider(storage: storage),
      );
      final config = const AccountCoreConfig(
        configPath: '',
        poolPath: '',
        filterPath: '',
        runtimeDir: '',
      );

      final starting = accounts.start(config);
      await storage.readEntered.future;
      final stopping = accounts.stop();
      var stopCompleted = false;
      stopping.then((_) => stopCompleted = true);
      await Future<void>.microtask(() {});
      expect(stopCompleted, isFalse);

      storage.allowRead.complete(null);
      // 测试环境可以不提供原生库；这里只验证 stop 等待启动操作收敛。
      await starting.then<void>((_) {}, onError: (_) {});
      await stopping;
      debugDefaultTargetPlatformOverride = null;
    },
  );

  test(
    'an unavailable account component never falls back to official core',
    () async {
      final primary = _RecordingTransport('primary');
      final routing = AccountRoutingTransport(
        primary: primary,
        accounts: AccountCoreService(),
      );

      await expectLater(
        routing.send(
          'GET',
          Uri.parse(
            'http://127.0.0.1:18921/api/v1/account/fanqie/capabilities',
          ),
        ),
        throwsA(
          isA<BackendRequestAborted>().having(
            (error) => error.fatal,
            'fatal',
            isTrue,
          ),
        ),
      );
      expect(primary.paths, isEmpty);
    },
  );
}

class _BlockingKeyStorage implements SecureKeyStorage {
  final readEntered = Completer<void>();
  final allowRead = Completer<String?>();

  @override
  Future<String?> read(String key) {
    if (!readEntered.isCompleted) readEntered.complete();
    return allowRead.future;
  }

  @override
  Future<void> write(String key, String value) async {}

  @override
  Future<void> delete(String key) async {}
}

class _RecordingTransport implements BackendTransport {
  _RecordingTransport(this.name, {this.baseUrl = 'http://127.0.0.1:18921'});

  final String name;
  @override
  final String baseUrl;
  final List<String> paths = [];
  final List<String> authorities = [];

  @override
  String get capability => '';

  @override
  Future<void> close() async {}

  @override
  Future<BackendResponse> send(
    String method,
    Uri url, {
    Uint8List? body,
    Duration? timeout,
    BackendRequest? request,
  }) async {
    paths.add(url.path);
    authorities.add(url.authority);
    return BackendResponse(200, Uint8List(0), 'application/json');
  }
}
