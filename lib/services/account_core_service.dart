import 'dart:convert';
import 'dart:ffi' as ffi;
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';

import 'app_log.dart';
import 'backend_transport.dart';
import 'secure_key_provider.dart';

/// 账号专用原生服务的启动参数。
class AccountCoreConfig {
  const AccountCoreConfig({
    required this.configPath,
    required this.poolPath,
    required this.filterPath,
    required this.runtimeDir,
    this.sourcePoolPath,
  });

  /// 为空时使用账号组件内置配置；仅在主核心资源部署失败时使用。
  final String configPath;
  final String poolPath;

  /// 为空时不加载主核心过滤器，账号请求仍使用自身路由白名单。
  final String filterPath;
  final String runtimeDir;

  /// 首次启动时复制主设备池，保留已经注册的设备身份；之后两个池独立写入。
  final String? sourcePoolPath;
}

typedef _StartNative = ffi.Pointer<Utf8> Function(ffi.Pointer<Utf8> input);
typedef _StartDart = ffi.Pointer<Utf8> Function(ffi.Pointer<Utf8> input);
typedef _StopNative = ffi.Pointer<Utf8> Function();
typedef _StopDart = ffi.Pointer<Utf8> Function();
typedef _FreeNative = ffi.Void Function(ffi.Pointer<Utf8> value);
typedef _FreeDart = void Function(ffi.Pointer<Utf8> value);

/// 独立账号核心的生命周期与 HTTP 传输。
///
/// 主核心始终由 flutter_rust_bridge 管理；账号库只暴露三个 C 函数。
/// 启动返回的令牌仅保存在内存中，不写入日志或磁盘。
class AccountCoreService {
  AccountCoreService({
    SecureKeyProvider? keys,
    this._library,
    this.supportedPlatforms = const {
      TargetPlatform.android,
      TargetPlatform.windows,
    },
  }) : _keys = keys ?? SecureKeyProvider.instance;

  static final AccountCoreService instance = AccountCoreService();

  final SecureKeyProvider _keys;
  final ffi.DynamicLibrary? _library;
  final Set<TargetPlatform> supportedPlatforms;

  BackendTransport? _transport;
  Future<void> _lifetime = Future<void>.value();

  bool get isRunning => _transport != null;
  BackendTransport? get transport => _transport;

  @visibleForTesting
  set transportForTest(BackendTransport? value) => _transport = value;

  /// 是否应由账号实例处理。普通内容接口仍走主核心，避免扩大分流范围。
  static bool handlesUri(Uri uri) => uri.path.startsWith('/api/v1/account/');

  Future<void> start(AccountCoreConfig config) {
    return _enqueueLifetime(() async {
      // 并发 start 与 stop 按调用顺序执行，避免重复拉起原生服务。
      if (_transport != null) return;
      if (!supportedPlatforms.contains(defaultTargetPlatform)) return;
      final poolKey = await _keys.devicePoolKey();
      await _seedPool(config, poolKey);
      final library = _library ?? _openLibrary();
      final start = library.lookupFunction<_StartNative, _StartDart>(
        'fq_account_start',
      );
      final free = library.lookupFunction<_FreeNative, _FreeDart>(
        'fq_account_free_string',
      );
      final payload = <String, Object?>{
        'config_path': config.configPath,
        'pool_path': config.poolPath,
        'filter_path': config.filterPath,
        'runtime_dir': config.runtimeDir,
        if (poolKey != null) 'pool_key': base64Encode(poolKey),
      };
      final input = jsonEncode(payload).toNativeUtf8();
      try {
        final result = start(input);
        final response = _readAndFree(result, free);
        final decoded = jsonDecode(response) as Map<String, dynamic>;
        if (decoded['ok'] != true) {
          throw StateError(decoded['error'] ?? '账号组件启动失败');
        }
        final port = decoded['port'] as int;
        final token = decoded['token'] as String;
        _transport = HttpBackendTransport(
          baseUrl: 'http://127.0.0.1:$port',
          capability: token,
        );
        AppLog.i('account-core', '账号专用服务已启动 port=$port');
      } finally {
        malloc.free(input);
      }
    });
  }

  Future<void> stop() {
    return _enqueueLifetime(() async {
      final transport = _transport;
      _transport = null;
      await transport?.close();
      if (!Platform.isAndroid && !Platform.isWindows) return;
      ffi.DynamicLibrary? library;
      try {
        library = _library ?? _openLibrary();
      } catch (_) {
        return;
      }
      try {
        final stop = library.lookupFunction<_StopNative, _StopDart>(
          'fq_account_stop',
        );
        final free = library.lookupFunction<_FreeNative, _FreeDart>(
          'fq_account_free_string',
        );
        final pointer = stop();
        final response = _readAndFree(pointer, free);
        final decoded = jsonDecode(response) as Map<String, dynamic>;
        if (decoded['ok'] != true) {
          AppLog.w('account-core', '停止账号服务失败：${decoded['error']}');
        }
      } catch (error) {
        AppLog.w('account-core', '停止账号服务异常（${error.runtimeType}）');
      }
    });
  }

  /// 将启停操作串行化；前一步失败也不能阻塞后续停止或重启。
  Future<void> _enqueueLifetime(Future<void> Function() operation) {
    final previous = _lifetime;
    final next = previous.catchError((Object _) {}).then((_) => operation());
    _lifetime = next.catchError((Object _) {});
    return next;
  }

  ffi.DynamicLibrary _openLibrary() {
    if (Platform.isAndroid) {
      return ffi.DynamicLibrary.open('libfq_account_core.so');
    }
    if (Platform.isWindows) {
      return ffi.DynamicLibrary.open('fq_account_core.dll');
    }
    throw UnsupportedError('当前平台尚未打包账号专用组件');
  }

  /// 首次复制必须在主核心启动前完成。加密池在密钥不可用时不能复制，
  /// 否则新实例会因无法解密而把已有设备移到一边。
  Future<void> _seedPool(AccountCoreConfig config, Uint8List? poolKey) async {
    final source = config.sourcePoolPath;
    if (source == null) return;
    final target = File(config.poolPath);
    if (await target.exists()) return;
    final sourceFile = File(source);
    if (!await sourceFile.exists()) return;
    final bytes = await sourceFile.readAsBytes();
    const magic = [0x46, 0x51, 0x50, 0x4f, 0x4f, 0x4c, 0x31];
    final encrypted =
        bytes.length >= magic.length &&
        _listEquals(bytes.sublist(0, magic.length), magic);
    if (encrypted && poolKey == null) {
      throw StateError('主设备池已加密，但当前无法读取设备池密钥');
    }
    await target.parent.create(recursive: true);
    await target.writeAsBytes(bytes, flush: true);
  }

  static bool _listEquals(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  static String _readAndFree(
    ffi.Pointer<Utf8> pointer,
    void Function(ffi.Pointer<Utf8>) free,
  ) {
    if (pointer == ffi.nullptr) {
      throw StateError('账号组件没有返回结果');
    }
    try {
      return pointer.toDartString();
    } finally {
      free(pointer);
    }
  }
}

/// 普通请求继续走主核心，账号请求在独立服务就绪后走账号库。
class AccountRoutingTransport implements BackendTransport {
  AccountRoutingTransport({required this.primary, required this.accounts});

  final BackendTransport primary;
  final AccountCoreService accounts;

  @override
  String get baseUrl => primary.baseUrl;

  @override
  String get capability => primary.capability;

  @override
  Future<BackendResponse> send(
    String method,
    Uri url, {
    Uint8List? body,
    Duration? timeout,
    BackendRequest? request,
  }) async {
    if (!AccountCoreService.handlesUri(url)) {
      return primary.send(
        method,
        url,
        body: body,
        timeout: timeout,
        request: request,
      );
    }
    final accountTransport = accounts.transport;
    if (accountTransport == null) {
      // 官方主核心没有账号路由，回退只会把“组件未启动”误报成“核心不支持”。
      throw BackendRequestAborted('账号服务尚未就绪', fatal: true);
    }
    final accountBase = Uri.parse(accountTransport.baseUrl);
    final accountUrl = accountBase.replace(
      path: url.path,
      query: url.hasQuery ? url.query : null,
      fragment: url.fragment.isEmpty ? null : url.fragment,
    );
    return accountTransport.send(
      method,
      accountUrl,
      body: body,
      timeout: timeout,
      request: request,
    );
  }

  @override
  Future<void> close() => primary.close();
}
