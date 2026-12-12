import '../models/hongguo_cloud_progress.dart';
import '../models/media_item.dart';
import '../models/series_detail.dart';
import 'api_client.dart';

/// 红果历史同步只依赖最小 API 表面，便于用固定响应测试错误边界。
abstract interface class HongguoHistoryApi {
  Future<Map<String, dynamic>> hongguoHistory({
    required String cookie,
    int limit = 50,
  });

  Future<SeriesDetail> seriesDetail(String seriesId, {bool strict});
}

class ApiHongguoHistory implements HongguoHistoryApi {
  ApiHongguoHistory([ApiClient? api]) : _api = api ?? ApiClient.instance;

  final ApiClient _api;

  @override
  Future<Map<String, dynamic>> hongguoHistory({
    required String cookie,
    int limit = 50,
  }) => _api.hongguoHistory(cookie: cookie, limit: limit);

  @override
  Future<SeriesDetail> seriesDetail(String seriesId, {bool strict = false}) =>
      _api.seriesDetail(seriesId, strict: strict);
}

class HongguoHistoryException implements Exception {
  const HongguoHistoryException(this.message, {this.authExpired = false});

  final String message;

  /// 只有明确的未登录错误才允许协调器清除红果会话。
  final bool authExpired;

  @override
  String toString() => message;
}

class HongguoHistorySyncResult {
  const HongguoHistorySyncResult({
    required this.total,
    required this.selected,
    required this.merged,
  });

  final int total;
  final int selected;
  final int merged;
}

/// B 阶段：只读拉取红果云端续播，按观看时间合并到本机。
///
/// 不上传、不删除云端记录，也不把云端缺失的逐集“已看”列表伪造出来。
class HongguoHistorySyncService {
  HongguoHistorySyncService({
    required this.api,
    required this.readLocal,
    required this.merge,
    required this.detail,
    this.canMerge,
  });

  final HongguoHistoryApi api;
  final Future<Map<String, Map<String, dynamic>>> Function() readLocal;
  final Future<int> Function(List<Map<String, dynamic>> records) merge;
  final Future<SeriesDetail> Function(String seriesId) detail;

  /// 详情补全后、写本机前再次确认账号仍属于本次请求；缺省不额外限制。
  final bool Function()? canMerge;

  Future<HongguoHistorySyncResult> pullHistory({required String cookie}) async {
    final Map<String, dynamic> response;
    try {
      response = await api.hongguoHistory(cookie: cookie);
    } on ApiException catch (error) {
      if (error.statusCode == 404 || error.statusCode == 405) {
        throw const HongguoHistoryException('当前核心不支持红果历史，请更新核心');
      }
      throw HongguoHistoryException('红果历史读取失败：${error.message}');
    }

    final payload = response['payload'];
    if (payload is! Map) {
      throw const HongguoHistoryException('红果历史响应缺少数据，请稍后重试');
    }
    final code = int.tryParse(payload['code']?.toString() ?? '') ?? -1;
    if (code != 0) {
      final message = payload['message']?.toString() ?? '';
      if (code == 101108 || message.contains('NOT_LOGIN')) {
        throw const HongguoHistoryException('红果登录已失效，请重新登录', authExpired: true);
      }
      throw HongguoHistoryException('红果云端暂不可用（错误码 $code），本机记录未更改');
    }
    final data = payload['data'];
    final rows = payload['video_data'] is List
        ? payload['video_data']
        : data is Map
        ? data['video_data']
        : null;
    if (rows is! List) {
      throw const HongguoHistoryException('红果历史格式已变化，本机记录未更改');
    }

    final cloud = HongguoCloudProgress.parseVideoData(rows);
    final local = await readLocal();
    final selected = <({HongguoCloudProgress progress, bool metadataOnly})>[];
    for (final progress in cloud) {
      final current = local[progress.seriesId];
      final localTime = (current?['time'] as num?)?.toInt() ?? 0;
      final needsType = !_hasResolvedType(current);
      if (current != null && localTime >= progress.updatedAtMs) {
        if (needsType) {
          selected.add((progress: progress, metadataOnly: true));
        }
        continue;
      }
      selected.add((progress: progress, metadataOnly: false));
    }
    if (selected.isEmpty) {
      return HongguoHistorySyncResult(
        total: cloud.length,
        selected: 0,
        merged: 0,
      );
    }

    final records = <Map<String, dynamic>>[];
    // 主内容核心不可用或详情接口失败时，一次失败后不再让每个云记录
    // 各等待一次超时；进度本身仍可独立合并，资料留待下次同步补全。
    var metadataUnavailable = false;
    for (final entry in selected) {
      final progress = entry.progress;
      final current = local[progress.seriesId];
      var title = current?['title']?.toString() ?? '';
      var cover = current?['cover']?.toString() ?? '';
      var videoType = _storedType(current);
      var categories = current?['categories'] is List
          ? [for (final value in current!['categories'] as List) '$value']
          : <String>[];
      // 标题或类型缺失时共用一次详情请求；失败不阻塞按 ID 导入进度。
      if ((title.isEmpty || videoType == null) && !metadataUnavailable) {
        try {
          final detail = await this.detail(progress.seriesId);
          if (title.isEmpty) title = detail.title;
          if (cover.isEmpty) cover = detail.cover;
          videoType ??= detail.videoType ?? VideoTypes.other;
          if (categories.isEmpty) categories = detail.categories;
        } catch (_) {
          metadataUnavailable = true;
          // 已有本机资料可兜底；其他未知类型等待下次同步重试。
        }
      }
      records.add(
        progress.toHistoryRecord(
          title: title,
          cover: cover,
          videoType: videoType,
          categories: categories,
          metadataOnly: entry.metadataOnly,
        ),
      );
    }
    if (canMerge case final allowed? when !allowed()) {
      return HongguoHistorySyncResult(
        total: cloud.length,
        selected: selected.length,
        merged: 0,
      );
    }
    final merged = await merge(records);
    return HongguoHistorySyncResult(
      total: cloud.length,
      selected: selected.length,
      merged: merged,
    );
  }

  static String? _storedType(Map<String, dynamic>? current) {
    final value = normalizeVideoType(current?['videoType']?.toString());
    if (value != null) return value;
    if (current?['kind'] == 'manju') return VideoTypes.motionComic;
    return null;
  }

  static bool _hasResolvedType(Map<String, dynamic>? current) =>
      _storedType(current) != null;

  /// 从现有历史快照建立按 seriesId 索引的只读视图。
  static Map<String, Map<String, dynamic>> indexLocalHistory(
    List<Map<String, dynamic>> history,
  ) {
    final result = <String, Map<String, dynamic>>{};
    for (final entry in history) {
      if (entry['kind'] != 'video') continue;
      final id =
          entry['seriesId']?.toString() ??
          entry['contentId']?.toString() ??
          entry['id']?.toString() ??
          '';
      if (id.isEmpty) continue;
      final previous = result[id];
      if (previous == null ||
          ((entry['time'] as num?)?.toInt() ?? 0) >
              ((previous['time'] as num?)?.toInt() ?? 0)) {
        result[id] = entry;
      }
    }
    return result;
  }
}
