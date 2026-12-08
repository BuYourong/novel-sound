import 'dart:async';

import 'package:hive_ce/hive.dart';

/// 一个尚未被完整云端列表确认的本机收藏变更。
class HongguoFavoritePendingChange {
  const HongguoFavoritePendingChange({
    required this.seriesId,
    required this.collected,
    required this.revision,
    required this.updatedAtMs,
    this.writeAttempted = false,
  });

  final String seriesId;
  final bool collected;
  final int revision;
  final int updatedAtMs;

  /// 请求已发出或已得到受理；超时后也按“结果不确定”处理。
  final bool writeAttempted;

  HongguoFavoritePendingChange markAttempted() => HongguoFavoritePendingChange(
    seriesId: seriesId,
    collected: collected,
    revision: revision,
    updatedAtMs: updatedAtMs,
    writeAttempted: true,
  );
}

class HongguoFavoriteSyncState {
  const HongguoFavoriteSyncState({
    this.cloudBaseline = const {},
    this.pending = const {},
    this.hasBaseline = false,
  });

  /// 最近一次完整回读确认的云端剧集 ID。
  final Set<String> cloudBaseline;
  final Map<String, HongguoFavoritePendingChange> pending;

  /// false 表示首次同步尚未完成，不能据此删除任何本机收藏。
  final bool hasBaseline;
}

/// 红果收藏的账号级同步状态。
///
/// 这里只保存数字剧集 ID、云端基线和操作修订号，不保存 Cookie。该 Hive
/// box 不进入 WebDAV 多端备份，避免一台设备的待删墓碑覆盖另一台设备。
class HongguoFavoriteSyncStore {
  HongguoFavoriteSyncStore([this._openBox]);

  static const boxName = 'hongguo_favorite_sync_v1';

  final Future<Box<dynamic>> Function()? _openBox;
  Box<dynamic>? _box;
  Future<void> _writeChain = Future<void>.value();

  Future<T> _serialized<T>(Future<T> Function() action) {
    final previous = _writeChain;
    final completer = Completer<void>();
    _writeChain = completer.future;
    return previous.then((_) async {
      try {
        return await action();
      } finally {
        completer.complete();
      }
    });
  }

  Future<void> init() async {
    _box ??= _boxIfOpen ?? await (_openBox?.call() ?? Hive.openBox(boxName));
  }

  Box<dynamic>? get _boxIfOpen {
    final box = _box;
    return box != null && box.isOpen ? box : null;
  }

  String _stateKey(String accountKey) => 'account:$accountKey';

  Future<HongguoFavoriteSyncState> load(String accountKey) async {
    final box = _boxIfOpen;
    if (box == null || accountKey.isEmpty) {
      return const HongguoFavoriteSyncState();
    }
    final raw = box.get(_stateKey(accountKey));
    if (raw is! Map) return const HongguoFavoriteSyncState();
    final baseline = <String>{};
    final rawBaseline = raw['baseline'];
    if (rawBaseline is Iterable) {
      for (final id in rawBaseline) {
        if (_validSeriesId(id)) baseline.add(id.toString());
      }
    }
    final pending = <String, HongguoFavoritePendingChange>{};
    final rawPending = raw['pending'];
    if (rawPending is Map) {
      for (final entry in rawPending.entries) {
        final id = entry.key.toString();
        final change = entry.value;
        if (!_validSeriesId(id) || change is! Map) continue;
        final revision = change['revision'];
        if (revision is! num) continue;
        pending[id] = HongguoFavoritePendingChange(
          seriesId: id,
          collected: change['collected'] == true,
          revision: revision.toInt(),
          updatedAtMs: change['updatedAtMs'] is num
              ? (change['updatedAtMs'] as num).toInt()
              : 0,
          writeAttempted: change['writeAttempted'] == true,
        );
      }
    }
    return HongguoFavoriteSyncState(
      cloudBaseline: baseline,
      pending: pending,
      hasBaseline: raw['hasBaseline'] == true,
    );
  }

  /// 用户操作覆盖同一剧集的旧意图；修订号单调递增，撤销不会另加一条队列。
  Future<void> recordUserChange({
    required String accountKey,
    required String seriesId,
    required bool collected,
    required int nowMs,
  }) {
    if (accountKey.isEmpty || !_validSeriesId(seriesId)) {
      return Future<void>.value();
    }
    return _serialized(() async {
      final state = await load(accountKey);
      final previous = state.pending[seriesId];
      final pending = {...state.pending};
      if (!collected &&
          previous != null &&
          previous.collected &&
          !previous.writeAttempted) {
        // 新增尚未发出就被撤销，云端从未收到这次操作。
        pending.remove(seriesId);
        await _write(
          accountKey,
          baseline: state.cloudBaseline,
          hasBaseline: state.hasBaseline,
          pending: pending,
        );
        return;
      }
      if (!collected &&
          previous == null &&
          state.hasBaseline &&
          !state.cloudBaseline.contains(seriesId)) {
        // 完整基线已确认它是本地独有项，删除不需要请求云端。
        return;
      }
      final revision = (previous?.revision ?? 0) + 1;
      pending[seriesId] = HongguoFavoritePendingChange(
        seriesId: seriesId,
        collected: collected,
        revision: revision,
        updatedAtMs: nowMs,
      );
      await _write(
        accountKey,
        baseline: state.cloudBaseline,
        hasBaseline: state.hasBaseline,
        pending: pending,
      );
    });
  }

  /// 计算另一台设备造成的云端取消。待处理 ID 代表本机有更新意图，不能覆盖。
  static Set<String> cloudDeletionRemovals({
    required HongguoFavoriteSyncState state,
    required Set<String> cloudIds,
    Set<String> protectedIds = const {},
  }) {
    if (!state.hasBaseline) return {};
    return {
      for (final id in state.cloudBaseline.difference(cloudIds))
        if (!state.pending.containsKey(id) && !protectedIds.contains(id)) id,
    };
  }

  /// 完整列表才能替换基线，并清除已经被云端实际状态确认的操作。
  Future<void> saveCloudSnapshot({
    required String accountKey,
    required Set<String> cloudIds,
    required bool complete,
  }) {
    if (!complete || accountKey.isEmpty) return Future<void>.value();
    return _serialized(() async {
      final state = await load(accountKey);
      final pending = <String, HongguoFavoritePendingChange>{};
      for (final entry in state.pending.entries) {
        final change = entry.value;
        final wasInCloud = state.cloudBaseline.contains(entry.key);
        final confirmed = change.collected
            ? cloudIds.contains(entry.key)
            : !cloudIds.contains(entry.key) &&
                  (wasInCloud || change.writeAttempted);
        if (confirmed) continue;
        pending[entry.key] = entry.value;
      }
      await _write(
        accountKey,
        baseline: cloudIds,
        hasBaseline: true,
        pending: pending,
      );
    });
  }

  /// 在发起网络写入前记录“结果不确定”，进程重启后仍会先回读而非盲重试。
  Future<void> markWriteAttempted({
    required String accountKey,
    required String seriesId,
    required int revision,
  }) {
    return _serialized(() async {
      final state = await load(accountKey);
      final change = state.pending[seriesId];
      if (change == null || change.revision != revision) return;
      final pending = {...state.pending, seriesId: change.markAttempted()};
      await _write(
        accountKey,
        baseline: state.cloudBaseline,
        hasBaseline: state.hasBaseline,
        pending: pending,
      );
    });
  }

  /// 一次完整回读仍未确认操作后，允许下次同步重试写入。
  Future<void> allowRetryAfterReconciliation({required String accountKey}) {
    return _serialized(() async {
      final state = await load(accountKey);
      final pending = {
        for (final entry in state.pending.entries)
          entry.key: HongguoFavoritePendingChange(
            seriesId: entry.value.seriesId,
            collected: entry.value.collected,
            revision: entry.value.revision,
            updatedAtMs: entry.value.updatedAtMs,
            writeAttempted: false,
          ),
      };
      await _write(
        accountKey,
        baseline: state.cloudBaseline,
        hasBaseline: state.hasBaseline,
        pending: pending,
      );
    });
  }

  Future<void> _write(
    String accountKey, {
    required Set<String> baseline,
    required bool hasBaseline,
    required Map<String, HongguoFavoritePendingChange> pending,
  }) async {
    final box = _boxIfOpen;
    if (box == null) throw StateError('红果收藏同步存储尚未初始化');
    await box.put(_stateKey(accountKey), {
      'baseline': baseline.toList()..sort(),
      'hasBaseline': hasBaseline,
      'pending': {
        for (final entry in pending.entries)
          entry.key: {
            'collected': entry.value.collected,
            'revision': entry.value.revision,
            'updatedAtMs': entry.value.updatedAtMs,
            'writeAttempted': entry.value.writeAttempted,
          },
      },
    });
  }

  static bool _validSeriesId(dynamic value) {
    final id = value?.toString() ?? '';
    return RegExp(r'^[0-9]{1,30}$').hasMatch(id);
  }
}
