import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/pages/fanqie_history_import_page.dart';
import 'package:fqapp/pages/mine_page.dart';
import 'package:fqapp/services/api_client.dart';
import 'package:fqapp/services/hongguo_account_coordinator.dart';
import 'package:fqapp/services/hongguo_favorite_sync_service.dart';
import 'package:fqapp/services/hongguo_history_sync_service.dart';
import 'package:fqapp/services/fanqie_account_session.dart';
import 'package:fqapp/services/platform_channel.dart';
import 'package:fqapp/services/secure_key_storage.dart';
import 'package:fqapp/services/app_theme_style.dart';
import 'package:fqapp/widgets/settings/settings_adaptive.dart';
import 'support/app_ui_host.dart';

void main() {
  testWidgets('minimal mine keeps the shared account management entry', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(400, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final style = AppThemeStyleStore()..value = AppThemeStyle.minimal;
    addTearDown(style.dispose);
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));

    await tester.pumpWidget(AppUiHost(store: style, home: const MinePage()));
    await tester.pumpAndSettle();

    final entry = find.byKey(const ValueKey('minimal-mine-accounts'));
    expect(entry, findsOneWidget);
    await tester.ensureVisible(entry);
    await tester.pumpAndSettle();
    await tester.tap(entry);
    await tester.pumpAndSettle();

    expect(find.byType(FanqieHistoryImportPage), findsOneWidget);
    expect(find.text('账号管理'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('hongguo login uses its own section and provider', (
    tester,
  ) async {
    const files = MethodChannel('fqapp/library_backup');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      files,
      (call) async => null,
    );
    addTearDown(() async {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        files,
        null,
      );
    });
    final channel = _FakeAccountChannel();
    final coordinator = HongguoAccountCoordinator(
      session: HongguoAccountSession(storage: InMemorySecureKeyStorage()),
      accountChannel: channel,
      api: _FakeApi(),
      androidOnly: false,
    );
    addTearDown(coordinator.dispose);
    final style = AppThemeStyleStore()..value = AppThemeStyle.archive;
    addTearDown(style.dispose);
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));

    await tester.pumpWidget(
      AppUiHost(
        store: style,
        home: FanqieHistoryImportPage(
          accountOnly: true,
          hongguoAccountSync: coordinator,
        ),
      ),
    );
    await tester.pumpAndSettle();

    final login = find.byKey(const ValueKey('hongguo-account-login'));
    final scrollable = find.descendant(
      of: find.byKey(const ValueKey('account-management-scroll')),
      matching: find.byType(Scrollable),
    );
    await tester.scrollUntilVisible(login, 300, scrollable: scrollable);
    expect(login, findsOneWidget);
    expect(find.text('红果短剧账号'), findsOneWidget);
    await tester.ensureVisible(login);
    await tester.tap(login);
    await tester.pumpAndSettle();

    expect(channel.loginArguments, {'provider': 'hongguo'});
    expect(coordinator.session.isLoggedIn, isTrue);
    await tester.scrollUntilVisible(login, -300, scrollable: scrollable);
    final row = tester.widget<SettingsActionRow>(login);
    expect(row.subtitle, contains('红果短剧账号已登录'));
    expect(
      find.byKey(const ValueKey('hongguo-account-logout')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('one sync action imports history and real favorites', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1220, 2712);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    const files = MethodChannel('fqapp/library_backup');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      files,
      (call) async => null,
    );
    addTearDown(() async {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        files,
        null,
      );
    });
    final session = _LoggedInSession();
    var historyCalls = 0;
    var favoriteCalls = 0;
    final coordinator = HongguoAccountCoordinator(
      session: session,
      accountChannel: _FakeAccountChannel(),
      api: _FakeApi(),
      androidOnly: false,
      historyLoader: (cookie) async {
        historyCalls++;
        return const HongguoHistorySyncResult(total: 2, selected: 2, merged: 1);
      },
    );
    addTearDown(coordinator.dispose);
    final style = AppThemeStyleStore()..value = AppThemeStyle.archive;
    addTearDown(style.dispose);
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));

    await tester.pumpWidget(
      AppUiHost(
        store: style,
        home: FanqieHistoryImportPage(
          accountOnly: true,
          hongguoAccountSync: coordinator,
          hongguoFavoriteLoader: (cookie) async {
            favoriteCalls++;
            return const HongguoFavoriteSyncResult(
              total: 3,
              addedOrUpdated: 2,
              skipped: 1,
            );
          },
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump();

    final pull = find.byKey(const ValueKey('hongguo-history-pull'));
    final scrollable = find.descendant(
      of: find.byKey(const ValueKey('account-management-scroll')),
      matching: find.byType(Scrollable),
    );
    await tester.scrollUntilVisible(pull, 300, scrollable: scrollable);
    await tester.ensureVisible(pull);
    final row = tester.widget<SettingsActionRow>(pull);
    expect(row.enabled, isTrue);
    row.onPressed?.call();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(historyCalls, 1);
    expect(favoriteCalls, 1);
    expect(find.textContaining('观看历史：共 2 部'), findsOneWidget);
    expect(find.textContaining('追剧收藏：云端 3 部'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('history failure keeps the specific account sync error', (
    tester,
  ) async {
    final session = _LoggedInSession();
    final coordinator = HongguoAccountCoordinator(
      session: session,
      accountChannel: _FakeAccountChannel(),
      api: _FakeApi(),
      androidOnly: false,
      historyLoader: (_) async {
        throw const HongguoHistoryException('云端响应缺少观看记录列表');
      },
    );
    addTearDown(coordinator.dispose);
    final style = AppThemeStyleStore()..value = AppThemeStyle.archive;
    addTearDown(style.dispose);
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));

    await tester.pumpWidget(
      AppUiHost(
        store: style,
        home: FanqieHistoryImportPage(
          accountOnly: true,
          hongguoAccountSync: coordinator,
          hongguoFavoriteLoader: (_) async => const HongguoFavoriteSyncResult(
            total: 0,
            addedOrUpdated: 0,
            skipped: 0,
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    final pull = find.byKey(const ValueKey('hongguo-history-pull'));
    final scrollable = find.descendant(
      of: find.byKey(const ValueKey('account-management-scroll')),
      matching: find.byType(Scrollable),
    );
    await tester.scrollUntilVisible(pull, 300, scrollable: scrollable);
    await tester.ensureVisible(pull);
    tester.widget<SettingsActionRow>(pull).onPressed?.call();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.textContaining('观看历史：云端响应缺少观看记录列表'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

class _LoggedInSession extends HongguoAccountSession {
  _LoggedInSession() : super(storage: InMemorySecureKeyStorage());

  @override
  bool get isLoggedIn => true;

  @override
  String? get cookie => 'sessionid=hongguo-secret';
}

class _FakeApi extends ApiClient {
  @override
  Future<Map<String, dynamic>> fanqieAccountCapabilities() async => {
    'data': {'hongguo_history_read': true, 'hongguo_progress_write': false},
  };
}

class _FakeAccountChannel extends AppMethodChannel {
  _FakeAccountChannel() : super('test/hongguo_account_section');

  dynamic loginArguments;

  @override
  Future<T?> invokeMethod<T>(String method, [dynamic arguments]) async {
    if (method == 'login') {
      loginArguments = arguments;
      return 'sessionid=hongguo-secret' as T;
    }
    return null;
  }
}
