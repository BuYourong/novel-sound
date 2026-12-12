import 'dart:async';

import 'package:flutter/foundation.dart';

import 'api_client.dart';
import '../models/media_item.dart';
import 'fanqie_account_session.dart';
import 'hongguo_favorite_sync_coordinator.dart';
import 'hongguo_favorite_sync_service.dart';
import 'hongguo_favorite_sync_store.dart';
import 'hongguo_history_sync_service.dart';
import 'hongguo_progress_sync_service.dart';
import 'hongguo_progress_sync_store.dart';
import 'library_store.dart';
import 'platform_channel.dart';
import 'shelf_store.dart';

class ApiHongguoProgressTransport implements HongguoProgressTransport {
  ApiHongguoProgressTransport([ApiClient? api])
    : _api = api ?? ApiClient.instance;

  final ApiClient _api;

  @override
  Future<void> uploadProgress({
    required String cookie,
    required Map<String, dynamic> entry,
    required int episodeCount,
    required int observedAtMs,
  }) async {
    final report = hongguoProgressReport(
      entry: entry,
      episodeCount: episodeCount,
      nowMs: observedAtMs,
    );
    await _api.hongguoUploadProgress(cookie: cookie, report: report);
  }
}

/// 红果账号、云端续播合并与受能力开关保护的进度上报入口。
class HongguoAccountCoordinator extends ChangeNotifier {
  HongguoAccountCoordinator({
    HongguoAccountSession? session,
    AppMethodChannel? accountChannel,
    ApiClient? api,
    HongguoProgressSyncService? progress,
    HongguoFavoriteSyncCoordinator? favorites,
    this._historyLoader,
    this.androidOnly = true,
    TargetPlatform? platform,
    this.favoriteChangeDebounce = const Duration(seconds: 2),
  }) : _session = session ?? HongguoAccountSession(),
       _api = api ?? ApiClient.instance,
       _accountChannel =
           accountChannel ?? const AppMethodChannel('fqapp/fanqie_account'),
       _platform = platform ?? defaultTargetPlatform {
    _progress =
        progress ??
        HongguoProgressSyncService(
          transport: ApiHongguoProgressTransport(_api),
          cookie: () => _session.cookie ?? '',
          store: HongguoProgressSyncStore(),
          accountKey: () {
            final cookie = _session.cookie;
            return cookie == null || cookie.isEmpty
                ? ''
                : HongguoFavoriteSyncCoordinator.accountKeyForCookie(cookie);
          },
        );
    _favorites = favorites ?? _createDefaultFavorites();
    _favorites.onLocalChange = _scheduleFavoriteSync;
    _session.addListener(_onSessionChanged);
    _progress.onAuthExpired = _handleAuthExpired;
  }

  static final HongguoAccountCoordinator instance = HongguoAccountCoordinator();

  final HongguoAccountSession _session;
  final AppMethodChannel _accountChannel;
  final ApiClient _api;
  final Future<HongguoHistorySyncResult> Function(String cookie)?
  _historyLoader;
  final bool androidOnly;
  final TargetPlatform _platform;
  final Duration favoriteChangeDebounce;
  late final HongguoProgressSyncService _progress;
  late final HongguoFavoriteSyncCoordinator _favorites;

  bool _busy = false;
  String? _lastError;
  String? _lastHistoryError;
  bool _capabilityChecked = false;
  bool _writeSupported = false;
  bool _historySupported = false;
  bool _favoriteWriteSupported = false;
  int _accountGeneration = 0;
  bool _disposed = false;
  HongguoHistorySyncResult? _lastHistoryResult;
  DateTime? _lastHistoryPullAt;
  Future<HongguoHistorySyncResult?>? _historyFlight;
  int? _historyFlightGeneration;
  Future<void>? _initializeFlight;

  HongguoAccountSession get session => _session;
  bool get supported =>
      !androidOnly ||
      _platform == TargetPlatform.android ||
      _platform == TargetPlatform.windows;
  bool get canWrite => supported && _writeSupported && _session.isLoggedIn;
  bool get canPullHistory =>
      supported && _historySupported && _session.isLoggedIn;
  String? get lastFavoriteError => _favorites.lastError;
  bool get busy => _busy;
  String? get lastError => _lastError;
  HongguoHistorySyncResult? get lastHistoryResult => _lastHistoryResult;
  String? get lastHistoryError => _lastHistoryError;

  Future<void> initialize() {
    // 与番茄协调器相同，启动重试或前后台恢复不能重复执行首次云同步。
    return _initializeFlight ??= _initializeOnce().onError((error, stack) {
      _initializeFlight = null;
      Error.throwWithStackTrace(error!, stack);
    });
  }

  Future<void> _initializeOnce() async {
    await _favorites.initialize();
    if (!supported) return;
    await _session.restore();
    await checkCapabilities();
    if (canPullHistory) await pullHistory();
    if (canPullHistory) await pullFavorites();
  }

  Future<void> checkCapabilities({bool force = false}) async {
    if (!supported || (_capabilityChecked && !force)) return;
    try {
      final payload = await _api.fanqieAccountCapabilities();
      final data = payload['data'];
      _writeSupported = data is Map && data['hongguo_progress_write'] == true;
      _historySupported = data is Map && data['hongguo_history_read'] == true;
      _favoriteWriteSupported =
          data is Map && data['hongguo_favorite_write'] == true;
      _favorites.writeSupported = _favoriteWriteSupported;
      _capabilityChecked = true;
      if (_writeSupported && _session.isLoggedIn) {
        final generation = _accountGeneration;
        unawaited(
          _progress.flushPendingProgress(force: true).then<void>((_) {
            if (generation == _accountGeneration) return;
            _progress.clear();
          }),
        );
      }
    } on ApiException catch (error) {
      if (error.statusCode == 404 || error.statusCode == 405) {
        _writeSupported = false;
        _historySupported = false;
        _favoriteWriteSupported = false;
        _favorites.writeSupported = false;
        _capabilityChecked = true;
      }
      // 其他网络或上游错误保持“未确认”，下次手动刷新可重试。
    } catch (_) {
      // 能力查询是可选网络行为，不能阻断 App 启动或产生未处理异步异常。
    }
    notifyListeners();
  }

  void _onSessionChanged() {
    _accountGeneration++;
    // 账号变化后，旧请求即使稍后返回也不能更新新账号的同步状态。
    _lastHistoryPullAt = null;
    _lastHistoryResult = null;
    _lastHistoryError = null;
    _historyFlight = null;
    _historyFlightGeneration = null;
    _favorites.resetAccount();
    _progress.clear();
    notifyListeners();
  }

  Future<void> _handleAuthExpired() async {
    _lastError = '红果登录已失效，请重新登录';
    if (_disposed) return;
    await _session.clear();
    try {
      // 只过期红果 WebView 会话，不能影响番茄 Cookie。
      await _accountChannel.invokeMethod<void>('clearSession', {
        'provider': 'hongguo',
      });
    } catch (_) {
      // 安全存储中的红果会话已清除，原生 WebView 下次登录会重新覆盖。
    }
    if (!_disposed) notifyListeners();
  }

  Future<void> reportVideoProgress(
    Map<String, dynamic> entry, {
    required int episodeCount,
    bool force = true,
  }) async {
    if (!canWrite || !isVideoKind(entry['kind']?.toString() ?? '')) return;
    final generation = _accountGeneration;
    await _progress.reportLocalProgress(
      entry,
      episodeCount: episodeCount,
      force: force,
    );
    if (generation != _accountGeneration) _progress.clear();
  }

  Future<void> flushPendingProgress() async {
    if (!canWrite) return;
    await _progress.flushPendingProgress(force: true);
  }

  Timer? _favoriteChangeTimer;
  bool _favoriteSyncQueued = false;

  void _scheduleFavoriteSync() {
    _favoriteChangeTimer?.cancel();
    if (favoriteChangeDebounce == Duration.zero) {
      unawaited(_runScheduledFavoriteSync());
      return;
    }
    _favoriteChangeTimer = Timer(
      favoriteChangeDebounce,
      () => unawaited(_runScheduledFavoriteSync()),
    );
  }

  Future<void> _runScheduledFavoriteSync() async {
    if (!canPullHistory) return;
    if (_favorites.isSyncing) {
      _favoriteSyncQueued = true;
      return;
    }
    await pullFavorites(force: true);
    if (_favoriteSyncQueued) {
      _favoriteSyncQueued = false;
      _scheduleFavoriteSync();
    }
  }

  Future<HongguoFavoriteSyncResult?> pullFavorites({bool force = false}) async {
    if (_session.cookie == null) return null;
    if (!_capabilityChecked) await checkCapabilities();
    if (!canPullHistory) return null;
    return _favorites.sync(force: force);
  }

  Future<void> recordFavoriteChange(String seriesId, bool collected) =>
      _favorites.recordUserChange(seriesId, collected);

  HongguoFavoriteSyncCoordinator _createDefaultFavorites() {
    return HongguoFavoriteSyncCoordinator(
      session: _session,
      store: HongguoFavoriteSyncStore(),
      service: HongguoFavoriteSyncService(
        api: ApiHongguoFavorites(_api),
        readLocal: () async => HongguoHistorySyncService.indexLocalHistory(
          await LibraryStore.instance.historyEntries(),
        ),
        merge: LibraryStore.instance.mergeHongguoCloudFavorites,
        // 元数据失败必须向上抛出，同步服务才能熔断本轮剩余详情请求。
        detail: (id) => _api.seriesDetail(id, strict: true),
        readShelfTypes: () async {
          final types = <String, String>{};
          for (final record in ShelfStore.instance.records()) {
            final item = record.item;
            if (!isVideoKind(item.kind)) continue;
            final type = normalizeVideoType(item.videoType);
            if (type != null) {
              types[item.seriesId ?? item.id] = type;
            }
          }
          return types;
        },
      ),
      updateFavorite: (cookie, seriesId, collected) =>
          _api.hongguoUpdateFavorite(
            cookie: cookie,
            seriesId: seriesId,
            collected: collected,
          ),
      removeCloudLocalFavorites:
          HongguoFavoriteSyncCoordinator.removeLocalFavorites,
    );
  }

  Future<HongguoHistorySyncResult?> pullHistory({bool force = false}) async {
    final cookie = _session.cookie;
    if (cookie == null) return null;
    final generation = _accountGeneration;
    if (!_capabilityChecked) await checkCapabilities();
    // 能力查询期间可能退出或切换账号，旧 Cookie 不能继续发起历史请求。
    if (generation != _accountGeneration || _session.cookie != cookie) {
      return null;
    }
    if (!canPullHistory) {
      _lastHistoryError = '当前核心不支持红果历史，请更新核心';
      return null;
    }
    final flight = _historyFlight;
    if (flight != null && _historyFlightGeneration == generation) {
      return flight;
    }
    final last = _lastHistoryPullAt;
    if (!force &&
        last != null &&
        DateTime.now().difference(last) < const Duration(seconds: 60)) {
      return Future<HongguoHistorySyncResult?>.value(_lastHistoryResult);
    }
    _lastHistoryPullAt = DateTime.now();
    final future = _pullHistory(cookie, generation);
    _historyFlight = future;
    _historyFlightGeneration = generation;
    return future.whenComplete(() {
      if (identical(_historyFlight, future)) {
        _historyFlight = null;
        _historyFlightGeneration = null;
      }
    });
  }

  Future<HongguoHistorySyncResult?> _pullHistory(
    String cookie,
    int generation,
  ) async {
    try {
      final loader = _historyLoader ?? _loadDefaultHistory;
      final result = await loader(cookie);
      if (generation != _accountGeneration) return null;
      _lastHistoryResult = result;
      _lastHistoryError = null;
      _lastError = null;
      notifyListeners();
      return result;
    } on HongguoHistoryException catch (error) {
      if (generation == _accountGeneration) {
        _lastHistoryError = error.message;
        _lastError = error.message;
        if (error.authExpired) await _handleAuthExpired();
        notifyListeners();
      }
      return null;
    } on ApiException catch (error) {
      if (generation == _accountGeneration) {
        _lastHistoryError = error.message;
        _lastError = '红果观看历史读取失败，本机记录未更改';
        if (error.upstreamCode == 101108 ||
            error.upstreamCode == 401 ||
            error.upstreamCode == 403) {
          await _handleAuthExpired();
        }
        notifyListeners();
      }
      return null;
    } catch (_) {
      if (generation == _accountGeneration) {
        _lastHistoryError = '读取失败，可稍后重试';
        _lastError = '红果观看历史读取失败，可稍后重试';
        notifyListeners();
      }
      return null;
    }
  }

  Future<HongguoHistorySyncResult> _loadDefaultHistory(String cookie) {
    final service = HongguoHistorySyncService(
      api: ApiHongguoHistory(_api),
      readLocal: () async => HongguoHistorySyncService.indexLocalHistory(
        await LibraryStore.instance.historyEntries(),
      ),
      merge: LibraryStore.instance.mergeHongguoCloudProgress,
      // 与收藏同步一致：详情异常用于触发熔断，不能在这里被吞成空资料。
      detail: (id) => _api.seriesDetail(id, strict: true),
      canMerge: () => _session.cookie == cookie,
    );
    return service.pullHistory(cookie: cookie);
  }

  Future<String?> login() async {
    if (!supported || _busy) return null;
    _busy = true;
    _lastError = null;
    notifyListeners();
    try {
      final cookie = await _accountChannel.invokeMethod<String>('login', {
        'provider': 'hongguo',
      });
      // 用户关闭登录窗口时保留原有状态，不当作成功或失败。
      if (cookie == null || cookie.isEmpty) return null;
      await _session.save(cookie);
      await checkCapabilities(force: true);
      if (canPullHistory) await pullHistory(force: true);
      if (canPullHistory) await pullFavorites(force: true);
      return null;
    } on FormatException catch (error) {
      _lastError = error.message;
      return _lastError;
    } catch (_) {
      _lastError = '红果登录未完成，请重试';
      return _lastError;
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  Future<void> logout() async {
    // 先让本地登录态立即失效，阻止等待原生清理期间继续合并旧账号数据。
    _favoriteChangeTimer?.cancel();
    _favoriteSyncQueued = false;
    await _session.clear();
    _lastError = null;
    notifyListeners();
    try {
      await _accountChannel.invokeMethod<void>('clearSession', {
        'provider': 'hongguo',
      });
    } catch (_) {
      // 安全存储中的红果 Cookie 已删除，原生 WebView 下次登录会重新覆盖。
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _progress.clear();
    _session.removeListener(_onSessionChanged);
    _favoriteChangeTimer?.cancel();
    super.dispose();
  }
}
