import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/fanqie_account_session.dart';
import 'package:fqapp/services/secure_key_storage.dart';

void main() {
  test(
    'hongguo and fanqie sessions use independent secure storage keys',
    () async {
      final storage = InMemorySecureKeyStorage();
      final fanqie = FanqieAccountSession(storage: storage);
      final hongguo = HongguoAccountSession(storage: storage);

      await fanqie.save('sessionid=fanqie-secret');
      await hongguo.save('sessionid=hongguo-secret');

      expect(fanqie.cookie, 'sessionid=fanqie-secret');
      expect(hongguo.cookie, 'sessionid=hongguo-secret');
      expect(
        await storage.read(FanqieAccountSession.storageKey),
        'sessionid=fanqie-secret',
      );
      expect(
        await storage.read(HongguoAccountSession.storageKey),
        'sessionid=hongguo-secret',
      );

      await hongguo.clear();
      expect(hongguo.isLoggedIn, isFalse);
      expect(fanqie.isLoggedIn, isTrue);
      expect(fanqie.cookie, 'sessionid=fanqie-secret');
      expect(await storage.read(FanqieAccountSession.storageKey), isNotNull);
    },
  );

  test('hongguo session restores only its own saved cookie', () async {
    final storage = InMemorySecureKeyStorage();
    await storage.write(
      HongguoAccountSession.storageKey,
      'sessionid_ss=hongguo-restored',
    );
    final session = HongguoAccountSession(storage: storage);

    await session.restore();

    expect(session.isLoggedIn, isTrue);
    expect(session.cookie, contains('hongguo-restored'));
    expect(session.toString(), isNot(contains('hongguo-restored')));
  });
}
