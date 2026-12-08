import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../models/media_item.dart';
import '../models/shelf_identity.dart';
import 'api_client.dart';
import 'fanqie_account_session.dart';
import 'hongguo_favorite_sync_service.dart';
import 'hongguo_favorite_sync_store.dart';
import 'shelf_group_store.dart';
import 'shelf_store.dart';

/// 红果收藏双向同步：本机操作先持久化，云端完整回读后才确认。
class HongguoFavoriteSyncCoordinator {
  HongguoFavoriteSyncCoordinator({
    required this.session,
    required this.store,
    required this.service,
    required this.updateFavorite,
    required this.removeCloudLocalFavorites,
    this.onLocalChange,
    this.nowMs,
  });

  final HongguoAccountSession session;
  final HongguoFavoriteSyncStore store;
  final HongguoFavoriteSyncService service;
  final Future<void> Function(String cookie, String seriesId, bool collected)
  updateFavorite;
  final Future<int> Function(Set<String> seriesIds) removeCloudLocalFavorites;
  final int Function()? nowMs;
  void Function()? onLocalChange;

  bool writeSupported = false;
  bool _storageReady = false;
  bool _syncing = false;
  final Map<String, bool> _latestIntents = {};
  String? _lastError;
  DateTime? _lastPullAt;

  String? get lastError => _lastError;
  bool get isSyncing => _syncing;

  static String accountKeyForCookie(String cookie) =>
      sha256.convert(utf8.encode(cookie)).toString();

  String? get accountKey {
    final cookie = session.cookie;
    return cookie == null || cookie.isEmpty
        ? null
        : accountKeyForCookie(cookie);
  }

  Future<void> initialize() async {
    try {
      await store.init();
      _storageReady = true;
    } catch (_) {
      _storageReady = false;
    }
    ShelfStore.userCollectionObserver = _onUserShelfChange;
  }

  Future<bool> _ensureStorage() async {
    if (_storageReady) return true;
    try {
      await store.init();
      _storageReady = true;
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> _onUserShelfChange(MediaItem item, bool collected) =>
      recordUserChange(item.seriesId ?? item.id, collected);

  /// 记录用户的最新收藏意图；同一剧集的撤销会覆盖尚未发出的旧意图。
  Future<void> recordUserChange(String seriesId, bool collected) async {
    final key = accountKey;
    if (key == null || !RegExp(r'^[0-9]{1,30}$').hasMatch(seriesId)) return;
    _latestIntents[seriesId] = collected;
    if (!await _ensureStorage()) return;
    try {
      await store.recordUserChange(
        accountKey: key,
        seriesId: seriesId,
        collected: collected,
        nowMs: _now,
      );
    } catch (_) {
      // 本地收藏操作不能被同步队列的磁盘故障阻断；内存守卫仍防止本次
      // 云端拉取把已取消条目写回，下次同步会重试持久化。
      _storageReady = false;
    }
    onLocalChange?.call();
  }

  /// 退出或切换账号后，旧账号的内存意图不能用于新账号。
  void resetAccount() {
    _latestIntents.clear();
    _lastError = null;
    _lastPullAt = null;
  }

  int get _now => nowMs?.call() ?? DateTime.now().millisecondsSinceEpoch;

  /// 本地移除不经过 ShelfStore.removeKeys，避免再次记录成用户取消并上传。
  static Future<int> removeLocalFavorites(Set<String> seriesIds) async {
    if (seriesIds.isEmpty) return 0;
    final keys = <String>[];
    final contentKeys = <String>[];
    for (final record in ShelfStore.instance.records()) {
      final item = record.item;
      if (!isVideoKind(item.kind) ||
          item.source != ShelfIdentity.fanqie ||
          !seriesIds.contains(item.seriesId ?? item.id)) {
        continue;
      }
      keys.add(ShelfStore.keyOf(item));
      contentKeys.add(ShelfStore.contentKeyOf(item));
    }
    if (keys.isEmpty) return 0;
    await ShelfStore.instance.removeKeys(keys, notifyUser: false);
    // 云端删除不能反向变成“本机取消”并再次上传。
    try {
      await ShelfGroupStore.instance.removeAssignments(contentKeys);
    } catch (_) {
      // 分组清理是附加操作，不能让已成功的云端删除回滚。
    }
    return keys.length;
  }

  Future<HongguoFavoriteSyncResult?> sync({bool force = false}) async {
    final cookie = session.cookie;
    final key = accountKey;
    if (cookie == null || key == null) return null;
    if (!await _ensureStorage()) {
      _lastError = '收藏同步存储暂不可用，本机收藏未更改';
      return null;
    }
    if (_syncing) return null;
    if (!force &&
        _lastPullAt != null &&
        DateTime.now().difference(_lastPullAt!) < const Duration(seconds: 60)) {
      return null;
    }
    _syncing = true;
    _lastPullAt = DateTime.now();
    var uploaded = 0;
    var removedByCloud = 0;
    try {
      var state = await store.load(key);
      final pending = state.pending.values.toList()
        ..sort((a, b) => a.updatedAtMs.compareTo(b.updatedAtMs));
      for (final change in pending) {
        if (!writeSupported) break;
        final latest = (await store.load(key)).pending[change.seriesId];
        if (latest == null || latest.revision != change.revision) continue;
        if (latest.writeAttempted) continue;
        if (accountKey != key || session.cookie != cookie) return null;
        await store.markWriteAttempted(
          accountKey: key,
          seriesId: change.seriesId,
          revision: change.revision,
        );
        try {
          await updateFavorite(cookie, change.seriesId, change.collected);
          uploaded++;
        } on ApiException catch (error) {
          if (error.upstreamCode == 101108 ||
              error.upstreamCode == 401 ||
              error.upstreamCode == 403) {
            await session.clear();
            return null;
          }
          // 超时、断网和 5xx 都可能已经到达云端；继续回读，不做盲目重试。
        } catch (_) {
          // 同上：以完整云端列表作为最终状态。
        }
      }

      state = await store.load(key);
      service.dynamicMergeGuard = (id) {
        if (accountKey != key || session.cookie != cookie) return false;
        final intent = _latestIntents[id];
        if (intent == false) return false;
        return !state.pending.containsKey(id) || state.pending[id]!.collected;
      };
      final result = await service.pullFavorites(cookie: cookie);
      if (accountKey != key || session.cookie != cookie) return null;
      if (!result.complete) {
        _lastError = null;
        return result;
      }

      // 详情补全期间用户可能又改了收藏，删除合并与确认都必须使用最新队列。
      state = await store.load(key);
      // 先计算云端删除，再保存快照；仍有待办的 ID 不会被云端删除覆盖。
      final protectedIds = {
        for (final entry in _latestIntents.entries)
          if (entry.value) entry.key,
      };
      final removals = HongguoFavoriteSyncStore.cloudDeletionRemovals(
        state: state,
        cloudIds: result.cloudSeriesIds,
        protectedIds: protectedIds,
      );
      if (removals.isNotEmpty) {
        removedByCloud = await removeCloudLocalFavorites(removals);
      }
      await store.saveCloudSnapshot(
        accountKey: key,
        cloudIds: result.cloudSeriesIds,
        complete: true,
      );
      await store.allowRetryAfterReconciliation(accountKey: key);
      final confirmedState = await store.load(key);
      _latestIntents.removeWhere(
        (id, intent) =>
            !confirmedState.pending.containsKey(id) &&
            result.cloudSeriesIds.contains(id) == intent,
      );
      _lastError = null;
      return result.copyWith(
        uploaded: uploaded,
        removedByCloud: removedByCloud,
      );
    } on HongguoFavoriteException catch (error) {
      _lastError = error.message;
      if (error.message.contains('登录')) await session.clear();
      return null;
    } on ApiException catch (error) {
      _lastError = error.message;
      if (error.upstreamCode == 101108 ||
          error.upstreamCode == 401 ||
          error.upstreamCode == 403) {
        await session.clear();
      }
      return null;
    } catch (_) {
      _lastError = '红果收藏同步失败，本机待同步操作已保留';
      return null;
    } finally {
      service.dynamicMergeGuard = null;
      _syncing = false;
    }
  }
}
