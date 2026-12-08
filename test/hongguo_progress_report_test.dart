import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/hongguo_progress_sync_service.dart';

void main() {
  test('prefers the complete series episode count over loaded episodes', () {
    expect(hongguoReportEpisodeCount(loadedCount: 30, seriesCount: 91), 91);
    expect(hongguoReportEpisodeCount(loadedCount: 30, seriesCount: 0), 30);
    expect(hongguoReportEpisodeCount(loadedCount: 0, seriesCount: 91), 91);
  });

  test('builds book_type=2 upload with send time and milliseconds', () {
    final report = hongguoProgressReport(
      entry: {
        'kind': 'video',
        'seriesId': '7500000000000000001',
        'episodeId': '7500000000000000002',
        'episode': 11,
        'position': 12.345,
        'duration': 90.0,
        // 云端合并产生的旧时间不能用于本次上报。
        'time': 1600000000000,
      },
      episodeCount: 80,
      nowMs: 1765000000123,
    );

    expect(report['book_id'], '7500000000000000001');
    expect(report['item_id'], '7500000000000000002');
    expect(report['vid_index'], 12);
    expect(report['current_play_time'], 12345);
    expect(report['current_total_time'], 90000);
    expect(report['episode_count'], 80);
    expect(report['read_timestamp_ms'], 1765000000123);
    expect(report['book_type'], 2);
    expect(report['progress'], 1372);
    expect(report['player_cumulative_total_duration'], 12345);
  });

  test('accepts the legacy manju playback identity as a short drama', () {
    final report = hongguoProgressReport(
      entry: {
        'kind': 'manju',
        'seriesId': '7500000000000000001',
        'episodeId': '7500000000000000002',
        'episode': 2,
        'position': 31.5,
        'duration': 120.0,
      },
      episodeCount: 24,
      nowMs: 1765000000123,
    );

    expect(report['book_id'], '7500000000000000001');
    expect(report['item_id'], '7500000000000000002');
    expect(report['vid_index'], 3);
    expect(report['book_type'], 2);
  });

  test('rejects records without stable numeric identities or video kind', () {
    expect(
      () => hongguoProgressReport(
        entry: {'kind': 'book', 'seriesId': '1001', 'episodeId': '1002'},
        episodeCount: 0,
        nowMs: 1,
      ),
      throwsArgumentError,
    );
    expect(
      () => hongguoProgressReport(
        entry: {'kind': 'video', 'seriesId': 'bad', 'episodeId': '1002'},
        episodeCount: 0,
        nowMs: 1,
      ),
      throwsArgumentError,
    );
    expect(
      () => hongguoProgressReport(
        entry: {
          'kind': 'video',
          'seriesId': '1001',
          'episodeId': '1002',
          // 未知目录序号不能伪装成第一集。
          'position': 10.0,
        },
        episodeCount: 0,
        nowMs: 1,
      ),
      throwsArgumentError,
    );
  });
}
