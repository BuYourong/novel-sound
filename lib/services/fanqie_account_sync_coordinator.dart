import 'dart:async';

import 'package:flutter/foundation.dart';

import '../models/fanqie_cloud_progress.dart';
import '../models/shelf_identity.dart';
import 'api_client.dart';
import 'app_log.dart';
import 'fanqie_account_session.dart';
import 'fanqie_library_import_service.dart';
import 'fanqie_progress_sync_service.dart';
import 'library_store.dart';
import 'platform_channel.dart';
import 'shelf_store.dart';

enum FanqieSyncAvailability { unsupported, signedOut, ready }

/// 连接账号会话、API 与进度队列的应用级协调器。
///
/// Android 与 Windows 启用账号同步；其他平台保留原有一次性导入。
class FanqieAccountSyncCoordinator extends ChangeNotifier {
  FanqieAccountSyncCoordinator({
    FanqieAccountSession? session,
    ApiClient? api,
    FanqieProgressSyncService? progress,
    this.androidOnly = true,
  }) : _session = session ?? FanqieAccountSession(),
       _api = api ?? ApiClient.instance {
    if (progress != null) {
      _progress = progress;
    } else {
      _progress = FanqieProgressSyncService(
        cloud: _ApiCloud(this),
        history: LibraryStore.instance,
        shelfMetadata: _shelfMetadata,
        bookMetadataLoader: _api.fanqieBookMetadata,
      );
    }
    _session.addListener(notifyListeners);
  }

  static final FanqieAccountSyncCoordinator instance =
      FanqieAccountSyncCoordinator();

  static const _accountChannel = AppMethodChannel('fqapp/fanqie_account');

  final FanqieAccountSession _session;
  final ApiClient _api;
  final bool androidOnly;
  late final FanqieProgressSyncService _progress;
  bool _capabilityChecked = false;
  bool _writeSupported = false;
  bool _capabilityKnown = false;
  bool _busy = false;
  String? _lastError;
  DateTime? _lastShelfSyncAt;
  Future<int?>? _shelfFlight;
  String? _shelfError;
  int _accountGeneration = 0;
  Future<void>? _initializeFlight;

  FanqieAccountSession get session => _session;
  bool get supported =>
      !androidOnly ||
      defaultTargetPlatform == TargetPlatform.android ||
      defaultTargetPlatform == TargetPlatform.windows;
  bool get canWrite => supported && _writeSupported && _session.isLoggedIn;
  FanqieSyncAvailability get availability => !supported
      ? FanqieSyncAvailability.unsupported
      : !_capabilityKnown
      ? FanqieSyncAvailability.signedOut
      : !_writeSupported
      ? FanqieSyncAvailability.unsupported
      : _session.isLoggedIn
      ? FanqieSyncAvailability.ready
      : FanqieSyncAvailability.signedOut;
  String? get lastError => _lastError;
  String? get shelfError => _shelfError;
  bool get busy => _busy;

  Future<void> initialize() {
    if (!supported) return Future.value();
    // 启动失败页和正常启动都可能触发初始化，共享同一个 Future，
    // 避免重复恢复会话、查询能力和拉取云端进度。
    return _initializeFlight ??= _initializeOnce().onError((error, stack) {
      _initializeFlight = null;
      Error.throwWithStackTrace(error!, stack);
    });
  }

  Future<void> _initializeOnce() async {
    await _session.restore();
    await checkCapabilities();
    if (_session.isLoggedIn) unawaited(pullProgress());
  }

  Future<void> checkCapabilities({bool force = false}) async {
    if (!supported || (_capabilityChecked && !force)) return;
    try {
      final payload = await _api.fanqieAccountCapabilities();
      final data = payload['data'];
      _writeSupported = data is Map && data['cloud_progress_write'] == true;
      _capabilityKnown = true;
      _capabilityChecked = true;
    } on ApiException catch (error) {
      // 404/405 才能确定是旧核心；启动竞态、超时等允许下次重试。
      if (error.statusCode == 404 || error.statusCode == 405) {
        _writeSupported = false;
        _capabilityKnown = true;
        _capabilityChecked = true;
      }
      AppLog.d(
        'fanqie-sync',
        'capability unavailable code=${error.statusCode}',
      );
    } catch (_) {
      // 未知状态不显示“请换核心”，登录或回前台时会重新检查。
    }
    notifyListeners();
  }

  Future<String?> login() async {
    if (!supported || _busy) return null;
    _busy = true;
    _lastError = null;
    notifyListeners();
    try {
      final cookie = await _accountChannel.invokeMethod<String>('login', {
        'provider': 'fanqie',
      });
      // 用户关闭登录窗口时保留原有状态，不当作成功或失败。
      if (cookie == null || cookie.isEmpty) return null;
      await _session.save(cookie);
      _accountGeneration++;
      _capabilityChecked = false;
      await checkCapabilities(force: true);
      if (_capabilityKnown && !_writeSupported) {
        _lastError = '当前核心不支持账号写入，请使用配套定制核心';
        return _lastError;
      }
      if (!_writeSupported) {
        _lastError = '暂时无法确认账号写入能力，请稍后重试';
        return _lastError;
      }
      await pullProgress(forceShelf: true);
      return null;
    } on FormatException catch (error) {
      _lastError = error.message;
      return _lastError;
    } catch (_) {
      _lastError = '登录未完成，请重试';
      return _lastError;
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  Future<void> logout() async {
    try {
      await _accountChannel.invokeMethod<void>('clearSession', {
        'provider': 'fanqie',
      });
    } catch (_) {
      // 即使原生清理失败，也必须删除本应用保存的 Cookie。
    }
    await _session.clear();
    _accountGeneration++;
    _lastShelfSyncAt = null;
    _shelfError = null;
    _lastError = null;
    notifyListeners();
  }

  Future<FanqiePullResult?> pullProgress({bool forceShelf = false}) async {
    final cookie = _session.cookie;
    if (cookie == null) return null;
    // 启动时核心尚未就绪等临时失败不能把同步永久关死；已确认旧核心时
    // _capabilityKnown=true 且 _capabilityChecked=true，不会反复请求。
    if (!_capabilityKnown) await checkCapabilities();
    if (!canWrite) return null;
    try {
      final shelf = await syncShelf(force: forceShelf);
      final result = await _progress.pullCloudProgress();
      _lastError = null;
      return result.withShelfChanged(shelf);
    } on ApiException catch (error) {
      if (error.upstreamCode == 401 || error.upstreamCode == 403) {
        await _session.clear();
        _lastError = '登录已失效，请重新登录';
      } else {
        _lastError = '云端进度读取失败，保留本机记录';
      }
      return null;
    } catch (_) {
      _lastError = '云端进度读取失败，保留本机记录';
      return null;
    }
  }

  Future<void> reportProgress(Map<String, dynamic> entry) async {
    if (!canWrite) return;
    await _progress.reportLocalProgress(entry);
  }

  Future<int?> syncShelf({bool force = false}) {
    if (!canWrite || _session.cookie == null) return Future.value(null);
    final inFlight = _shelfFlight;
    if (inFlight != null) return inFlight;
    final last = _lastShelfSyncAt;
    if (!force &&
        last != null &&
        DateTime.now().difference(last) < const Duration(minutes: 10)) {
      return Future.value(null);
    }
    final generation = _accountGeneration;
    final future = _syncShelfOnce(generation);
    _shelfFlight = future;
    return future.whenComplete(() {
      if (identical(_shelfFlight, future)) _shelfFlight = null;
    });
  }

  Future<int?> _syncShelfOnce(int generation) async {
    final cookie = _session.cookie;
    if (cookie == null) return null;
    final sources = <Map<String, dynamic>>[];
    try {
      for (final resource in ['shelf_list', 'shelf_info']) {
        final payload = await _api.fanqieLibraryResource(
          cookie: cookie,
          resource: resource,
          bookType: 0,
        );
        final inner = payload['payload'];
        final code = inner is Map ? inner['code'] : null;
        final success =
            payload['upstream_status'] == 200 && (code == 0 || code == 200);
        sources.add({
          'resource': resource,
          'status': success ? 'received' : 'failed',
          'payload': ?inner,
        });
      }
      if (sources.every((source) => source['status'] != 'received')) {
        throw StateError('书架接口未成功');
      }
      final count = await FanqieLibraryImportService().mergeShelfSources(
        sources,
      );
      if (generation != _accountGeneration) return null;
      _lastShelfSyncAt = DateTime.now();
      _shelfError = null;
      notifyListeners();
      return count;
    } on ApiException catch (error) {
      if (generation == _accountGeneration &&
          (error.upstreamCode == 401 || error.upstreamCode == 403)) {
        await _session.clear();
        _lastError = '登录已失效，请重新登录';
      }
      _shelfError = '书架同步失败，本机书架未被删除';
      AppLog.d('fanqie-sync', 'shelf failed code=${error.statusCode}');
      return null;
    } catch (error) {
      _shelfError = '书架同步失败，本机书架未被删除';
      AppLog.d('fanqie-sync', 'shelf failed type=${error.runtimeType}');
      return null;
    }
  }

  Future<void> retryPending() async {
    if (!canWrite) return;
    await _progress.retryPendingWrites();
  }

  Future<void> flushPendingProgress() async {
    if (!canWrite) return;
    await _progress.flushPendingProgress();
  }

  Future<Map<String, dynamic>?> loadParagraphComments({
    required String bookId,
    required String groupId,
    required String itemVersion,
    required int paraIndex,
    int count = 20,
    String? cursor,
  }) async {
    final cookie = _session.cookie;
    if (!canWrite || cookie == null) return null;
    try {
      return await _api.fanqieAccountParagraphComments(
        cookie: cookie,
        bookId: bookId,
        groupId: groupId,
        itemVersion: itemVersion,
        paraIndex: paraIndex,
        count: count,
        cursor: cursor,
      );
    } on ApiException catch (error) {
      if (error.upstreamCode == 401 || error.upstreamCode == 403) {
        await _session.clear();
        _lastError = '登录已失效，请重新登录';
      }
      return null;
    } catch (_) {
      // 已登录读取失败时由调用方回退匿名列表，不阻塞段评浏览。
      return null;
    }
  }

  Future<void> diggParagraphComment({
    required String bookId,
    required String commentId,
    required bool liked,
  }) async {
    final cookie = _session.cookie;
    if (!canWrite || cookie == null) {
      throw StateError('账号点赞不可用');
    }
    try {
      await _api.fanqieDiggParagraphComment(
        cookie: cookie,
        bookId: bookId,
        commentId: commentId,
        liked: liked,
      );
    } on ApiException catch (error) {
      if (error.upstreamCode == 401 || error.upstreamCode == 403) {
        await _session.clear();
      }
      rethrow;
    }
  }
}

Map<String, dynamic>? _shelfMetadata(String bookId) {
  if (!ShelfStore.instance.isReady) return null;
  for (final record in ShelfStore.instance.records()) {
    final item = record.item;
    if (item.kind != 'book' ||
        item.id != bookId ||
        item.source != ShelfIdentity.fanqie) {
      continue;
    }
    return {'title': item.title, 'cover': item.cover, 'author': item.author};
  }
  return null;
}

class _ApiCloud implements FanqieCloudTransport {
  _ApiCloud(this._coordinator);
  final FanqieAccountSyncCoordinator _coordinator;

  @override
  Future<List<FanqieCloudProgress>> fetchProgress() async {
    final cookie = _coordinator._session.cookie;
    if (cookie == null) throw StateError('未登录');
    final payload = await _coordinator._api.fanqieLibraryResource(
      cookie: cookie,
      resource: 'progress_list',
      bookType: 0,
    );
    final inner = payload['payload'];
    if (inner is! Map) throw StateError('云端进度响应无效');
    final envelope = Map<String, dynamic>.from(inner);
    final code = envelope['code'];
    if (code != 0 && code != 200) {
      final numeric = code is int ? code : int.tryParse('$code');
      throw ApiException(
        '${envelope['message'] ?? '云端进度读取失败'}',
        upstreamCode: numeric,
      );
    }
    return FanqieCloudProgress.parseResponse(envelope);
  }

  @override
  Future<void> reportProgress(Map<String, dynamic> report) async {
    final cookie = _coordinator._session.cookie;
    if (cookie == null) throw StateError('未登录');
    await _coordinator._api.fanqieReportProgress(
      cookie: cookie,
      report: report,
    );
  }
}
