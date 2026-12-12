import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/app_identity.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('fqapp/app');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    messenger.setMockMethodCallHandler(channel, null);
  });

  test('Android bridge failures fall back to the default label', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    messenger.setMockMethodCallHandler(channel, (call) async {
      throw PlatformException(code: 'UNAVAILABLE');
    });

    expect(await loadApplicationLabel(), defaultApplicationLabel);
  });

  test('blank Android labels fall back to the default label', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    messenger.setMockMethodCallHandler(channel, (call) async => '  ');

    expect(await loadApplicationLabel(), defaultApplicationLabel);
  });

  test(
    'Windows uses the coexist label without querying the Android bridge',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      var calls = 0;
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls++;
        return '不应使用';
      });

      expect(await loadApplicationLabel(), '什锦铺·改');
      expect(calls, 0);
    },
  );

  test('other desktop platforms keep the default label', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;

    expect(await loadApplicationLabel(), defaultApplicationLabel);
  });
}
