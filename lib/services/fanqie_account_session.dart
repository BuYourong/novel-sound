import 'package:flutter/foundation.dart';

import 'native_secure_key_storage.dart';
import 'secure_key_storage.dart';

/// 番茄网页登录 Cookie 的安全存储与状态。
///
/// Cookie 不进入备份、日志或多端同步文件；UI 只观察是否登录。
class FanqieAccountSession extends ChangeNotifier {
  FanqieAccountSession({SecureKeyStorage? storage})
    : _storage =
          storage ??
          (defaultTargetPlatform == TargetPlatform.android
              ? const MethodChannelSecureKeyStorage()
              : const FlutterSecureKeyStorage());

  static const storageKey = 'fanqie_account_cookie_v1';
  static const _sessionNames = {'sessionid', 'sessionid_ss', 'sid_tt'};

  /// 子类使用独立存储键，避免两个账号互相覆盖或清除。
  String get storageKeyName => storageKey;

  final SecureKeyStorage _storage;
  String? _cookie;
  bool _restored = false;

  bool get isLoggedIn => _cookie?.isNotEmpty ?? false;
  String? get cookie => _cookie;
  bool get restored => _restored;

  Future<void> restore() async {
    if (_restored) return;
    _restored = true;
    try {
      final saved = await _storage.read(storageKeyName);
      if (saved != null && validCookie(saved)) {
        _cookie = saved;
      } else if (saved != null) {
        await _storage.delete(storageKeyName);
      }
    } catch (_) {
      // 安全存储暂时不可用时按未登录处理，不阻塞阅读；下次启动允许重试。
      _restored = false;
    }
    notifyListeners();
  }

  Future<void> save(String value) async {
    final cookie = value.trim();
    if (!validCookie(cookie)) {
      throw const FormatException('未取得有效登录态，请重新登录');
    }
    await _storage.write(storageKeyName, cookie);
    _cookie = cookie;
    _restored = true;
    notifyListeners();
  }

  Future<void> clear() async {
    _cookie = null;
    try {
      await _storage.delete(storageKeyName);
    } finally {
      notifyListeners();
    }
  }

  static bool validCookie(String cookie) {
    if (cookie.isEmpty || cookie.length > 12 * 1024) return false;
    if (cookie.codeUnits.any((byte) => byte < 0x20 || byte > 0x7e)) {
      return false;
    }
    return cookie.split(';').any((part) {
      final pair = part.trim();
      final separator = pair.indexOf('=');
      if (separator <= 0 || separator == pair.length - 1) return false;
      final name = pair.substring(0, separator);
      return _sessionNames.contains(name);
    });
  }

  @override
  String toString() => 'FanqieAccountSession(loggedIn=$isLoggedIn)';
}

/// 红果网页登录 Cookie 的独立安全存储与状态。
///
/// 红果与番茄的 WebView 会话、业务接口和存储键均分开，退出其中一个不会
/// 删除另一个的登录态。Cookie 同样不得进入日志、备份或多端同步文件。
class HongguoAccountSession extends FanqieAccountSession {
  HongguoAccountSession({super.storage});

  static const storageKey = 'hongguo_account_cookie_v1';

  @override
  String get storageKeyName => storageKey;

  @override
  String toString() => 'HongguoAccountSession(loggedIn=$isLoggedIn)';
}
