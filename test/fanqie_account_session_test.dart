import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/fanqie_account_session.dart';
import 'package:fqapp/services/secure_key_storage.dart';

void main() {
  test(
    'saves only a valid session cookie and never exposes it in state',
    () async {
      final storage = InMemorySecureKeyStorage();
      final session = FanqieAccountSession(storage: storage);

      await session.save('a=1; sessionid=secret; b=2');
      expect(session.isLoggedIn, isTrue);
      expect(session.cookie, 'a=1; sessionid=secret; b=2');
      expect(session.toString(), isNot(contains('secret')));

      await session.clear();
      expect(session.isLoggedIn, isFalse);
      expect(session.cookie, isNull);
      expect(await storage.read(FanqieAccountSession.storageKey), isNull);
    },
  );

  test(
    'rejects missing session, oversized and non-ASCII credentials',
    () async {
      final session = FanqieAccountSession(storage: InMemorySecureKeyStorage());

      await expectLater(session.save('a=1; csrf=x'), throwsFormatException);
      await expectLater(session.save('sessionid=密'), throwsFormatException);
      await expectLater(
        session.save('sessionid=${'x' * 13000}'),
        throwsFormatException,
      );
      expect(session.isLoggedIn, isFalse);
    },
  );

  test('restores login state from secure storage', () async {
    final storage = InMemorySecureKeyStorage();
    await storage.write(
      FanqieAccountSession.storageKey,
      'sid_tt=secret; sessionid_ss=secret2',
    );
    final session = FanqieAccountSession(storage: storage);
    await session.restore();

    expect(session.isLoggedIn, isTrue);
    expect(session.cookie, contains('sid_tt=secret'));
  });
}
