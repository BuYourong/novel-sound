import '../models/hongguo_cloud_favorite.dart';
import '../models/media_item.dart';
import '../models/series_detail.dart';
import 'api_client.dart';
import 'library_store.dart';

abstract interface class HongguoFavoritesApi {
  Future<Map<String, dynamic>> hongguoFavorites({
    required String cookie,
    String targetUserId,
  });
}

class ApiHongguoFavorites implements HongguoFavoritesApi {
  ApiHongguoFavorites([ApiClient? api]) : _api = api ?? ApiClient.instance;

  final ApiClient _api;

  @override
  Future<Map<String, dynamic>> hongguoFavorites({
    required String cookie,
    String targetUserId = '',
  }) => _api.hongguoFavorites(cookie: cookie, targetUserId: targetUserId);
}

class HongguoFavoriteException implements Exception {
  const HongguoFavoriteException(this.message);

  final String message;

  @override
  String toString() => message;
}

class HongguoFavoriteSyncResult {
  const HongguoFavoriteSyncResult({
    required this.total,
    required this.addedOrUpdated,
    required this.skipped,
    this.cloudSeriesIds = const {},
    this.complete = true,
    this.uploaded = 0,
    this.removedByCloud = 0,
  });

  final int total;
  final int addedOrUpdated;
  final int skipped;
  final Set<String> cloudSeriesIds;

  /// 只有完整列表才能用于确认取消和计算云端删除。
  final bool complete;
  final int uploaded;
  final int removedByCloud;

  HongguoFavoriteSyncResult copyWith({int? uploaded, int? removedByCloud}) =>
      HongguoFavoriteSyncResult(
        total: total,
        addedOrUpdated: addedOrUpdated,
        skipped: skipped,
        cloudSeriesIds: cloudSeriesIds,
        complete: complete,
        uploaded: uploaded ?? this.uploaded,
        removedByCloud: removedByCloud ?? this.removedByCloud,
      );
}

/// 只同步红果真实追剧收藏；观看历史不会在这里被自动加入书架。
class HongguoFavoriteSyncService {
  HongguoFavoriteSyncService({
    required this.api,
    required this.readLocal,
    required this.merge,
    required this.detail,
    this.readShelfTypes = _emptyShelfTypes,
    this.canMergeFavorite,
  });

  HongguoFavoritesApi api;
  final Future<Map<String, Map<String, dynamic>>> Function() readLocal;

  /// 已收藏条目的分类缓存，避免每次同步都重新请求全部详情。
  final Future<Map<String, String>> Function() readShelfTypes;

  static Future<Map<String, String>> _emptyShelfTypes() async => const {};
  final Future<HongguoFavoriteMergeResult> Function(
    List<HongguoCloudFavorite> favorites,
  )
  merge;
  final Future<SeriesDetail> Function(String seriesId) detail;

  /// 详情补全和合并可能耗时；账号变化或用户取消后必须停止写本地书架。
  final bool Function(String seriesId)? canMergeFavorite;

  /// 协调器在一次同步期间安装的动态守卫，优先于静态守卫。
  bool Function(String seriesId)? dynamicMergeGuard;

  bool _allowsMerge(String seriesId) =>
      (dynamicMergeGuard ?? canMergeFavorite)?.call(seriesId) ?? true;

  Future<HongguoFavoriteSyncResult> pullFavorites({
    required String cookie,
  }) async {
    final Map<String, dynamic> response;
    try {
      response = await api.hongguoFavorites(cookie: cookie);
    } on ApiException catch (error) {
      if (error.statusCode == 404 || error.statusCode == 405) {
        throw const HongguoFavoriteException('当前核心不支持红果收藏，请更新核心');
      }
      throw HongguoFavoriteException('红果收藏读取失败：${error.message}');
    }

    final payload = response['payload'];
    if (payload is! Map) {
      throw const HongguoFavoriteException('红果收藏响应缺少数据，请稍后重试');
    }
    final code = int.tryParse(payload['code']?.toString() ?? '') ?? -1;
    final message = payload['message']?.toString() ?? '';
    if (code != 0) {
      if (code == 101108 || message.contains('NOT_LOGIN')) {
        throw const HongguoFavoriteException('红果登录已失效，请重新登录');
      }
      throw HongguoFavoriteException('红果收藏暂不可用（错误码 $code），本机收藏未更改');
    }
    final data = payload['data'];
    final rows = payload['video_shelf_info'] is List
        ? payload['video_shelf_info']
        : data is Map
        ? data['video_shelf_info']
        : null;
    if (rows is! List) {
      throw const HongguoFavoriteException('红果收藏格式已变化，本机收藏未更改');
    }

    final favorites = HongguoCloudFavorite.parseVideoShelfInfo(rows);
    final validRowCount = rows.where((row) {
      if (row is! Map) return false;
      final video = row['video_data'] is Map
          ? row['video_data'] as Map
          : const {};
      final id =
          (row['series_id'] ?? row['group_id'] ?? video['series_id'] ?? '')
              .toString();
      return RegExp(r'^[0-9]{1,30}$').hasMatch(id);
    }).length;
    final parseComplete =
        validRowCount == favorites.length && rows.length == validRowCount;
    final local = await readLocal();
    final shelfTypes = await readShelfTypes();
    final enriched = <HongguoCloudFavorite>[];
    // 元数据是展示增强，不是收藏同步的前置条件。首个详情请求失败后
    // 熔断本轮剩余请求，避免主核心故障把每次同步放大成 N 次超时。
    var metadataUnavailable = false;
    for (final favorite in favorites) {
      if (!_allowsMerge(favorite.seriesId)) {
        continue;
      }
      final current = local[favorite.seriesId];
      var title = favorite.title;
      var cover = favorite.cover;
      var videoType =
          normalizeVideoType(favorite.videoType) ?? favorite.videoType;
      var typeResolved =
          favorite.typeResolved ||
          normalizeVideoType(favorite.videoType) != null;
      final cachedType = normalizeVideoType(shelfTypes[favorite.seriesId]);
      if (!typeResolved && cachedType != null) {
        videoType = cachedType;
        typeResolved = true;
      }

      // 标题补全和类型补全共用一次详情请求；失败时保留本机分类，下次重试。
      if ((title.isEmpty || !typeResolved) && !metadataUnavailable) {
        try {
          final detail = await this.detail(favorite.seriesId);
          if (title.isEmpty) title = detail.title;
          if (cover.isEmpty) cover = detail.cover;
          if (!typeResolved) {
            videoType = detail.videoType ?? VideoTypes.other;
            typeResolved = true;
          }
        } catch (_) {
          metadataUnavailable = true;
          // 合并阶段还会尝试本机书架；仍无标题时跳过，不创建空卡片。
        }
      }
      if (cover.isEmpty) {
        final localCover = current?['cover']?.toString() ?? '';
        if (localCover.isNotEmpty) cover = localCover;
      }
      if (!_allowsMerge(favorite.seriesId)) {
        continue;
      }
      enriched.add(
        HongguoCloudFavorite(
          seriesId: favorite.seriesId,
          title: title,
          cover: cover,
          addedAtMs: favorite.addedAtMs,
          episodeId: favorite.episodeId,
          episodeIndex: favorite.episodeIndex,
          episodeCount: favorite.episodeCount,
          kind: favorite.kind,
          categories: favorite.categories,
          videoType: videoType,
          typeResolved: typeResolved,
        ),
      );
    }
    final result = await merge(enriched);
    final cloudIds = favorites.map((favorite) => favorite.seriesId).toSet();
    final pageData = data is Map ? data : payload;
    final hasMore = pageData['has_more'] == true;
    final nextOffset = int.tryParse(pageData['next_offset']?.toString() ?? '');
    final total = int.tryParse(pageData['total']?.toString() ?? '');
    final complete =
        parseComplete &&
        !hasMore &&
        (nextOffset == null || nextOffset <= 0) &&
        (total == null || total <= rows.length);
    return HongguoFavoriteSyncResult(
      total: favorites.length,
      addedOrUpdated: result.addedOrUpdated,
      skipped: result.skipped,
      cloudSeriesIds: cloudIds,
      complete: complete,
    );
  }
}
