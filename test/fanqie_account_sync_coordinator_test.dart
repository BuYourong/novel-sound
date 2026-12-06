import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/api_client.dart';
import 'package:fqapp/services/fanqie_account_session.dart';
import 'package:fqapp/services/fanqie_account_sync_coordinator.dart';
import 'package:fqapp/services/secure_key_storage.dart';

void main() {
  test(
    'temporary capability failure is retried by the next progress pull',
    () async {
      final api = _CapabilityApi();
      final session = FanqieAccountSession(storage: InMemorySecureKeyStorage());
      await session.save('sessionid=secret');
      final coordinator = FanqieAccountSyncCoordinator(
        session: session,
        api: api,
        androidOnly: false,
      );
      addTearDown(coordinator.dispose);

      await coordinator.checkCapabilities();
      expect(api.capabilityCalls, 1);
      expect(coordinator.canWrite, isFalse);

      final result = await coordinator.pullProgress();
      expect(api.capabilityCalls, 2);
      expect(coordinator.canWrite, isTrue);
      expect(result, isNotNull);
    },
  );
}

class _CapabilityApi extends ApiClient {
  int capabilityCalls = 0;

  @override
  Future<Map<String, dynamic>> fanqieAccountCapabilities() async {
    capabilityCalls++;
    if (capabilityCalls == 1) {
      throw const ApiException('暂时不可用', statusCode: 503);
    }
    return {
      'data': {'cloud_progress_write': true},
    };
  }

  @override
  Future<Map<String, dynamic>> fanqieLibraryResource({
    required String cookie,
    required String resource,
    String? deviceId,
    int offset = 0,
    int bookType = 0,
    List<String> bookIds = const [],
    String? folderId,
  }) async {
    return {
      'payload': {'code': 0, 'data': []},
    };
  }
}
