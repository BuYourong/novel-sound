import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/fanqie_cloud_progress.dart';

void main() {
  group('FanqieCloudProgress', () {
    test('parses App progress and converts total rate to local 0..1', () {
      final page = FanqieCloudProgress.parseResponse({
        'code': 0,
        'data': [
          {
            'book_id': '100',
            'book_type': 0,
            'item_id': '200',
            'order': '244',
            'read_timestamp_ms': '1796544351000',
            'progress_rate': '0.3328',
            'page_progress_rate': '0.2861',
            'paragraph_id': '112',
            'paragraph_offset': '7',
          },
        ],
      });

      expect(page, hasLength(1));
      final progress = page.single;
      expect(progress.bookId, '100');
      expect(progress.itemId, '200');
      expect(progress.readAtMs, 1796544351000);
      expect(progress.totalProgress, closeTo(0.3328, 0.000001));
      expect(progress.chapterIndex, 243);
      expect(progress.paragraphId, '112');

      final record = progress.toHistoryRecord();
      expect(record['chapterId'], '200');
      expect(record['episode'], 243);
      expect(record['progress'], closeTo(0.3328, 0.000001));
      expect(record['time'], 1796544351000);
      expect(record['officialAnchor']['paragraph_id'], '112');
      expect(record['fanqieImported'], isTrue);
    });

    test('falls back to read_progress basis points and seconds timestamp', () {
      final progress = FanqieCloudProgress.fromRaw({
        'book_id': '101',
        'item_id': '201',
        'read_timestamp': '1796544351',
        'read_progress': 9950,
      });

      expect(progress, isNotNull);
      expect(progress!.readAtMs, 1796544351000);
      expect(progress.totalProgress, closeTo(0.995, 0.000001));
      expect(progress.chapterIndex, isNull);
    });

    test('newer cloud record wins only when local position is older', () {
      expect(
        shouldApplyFanqieCloudProgress(
          localTimeMs: 100,
          cloudTimeMs: 200,
          localHasPosition: true,
        ),
        isTrue,
      );
      expect(
        shouldApplyFanqieCloudProgress(
          localTimeMs: 200,
          cloudTimeMs: 200,
          localHasPosition: true,
        ),
        isFalse,
      );
      expect(
        shouldApplyFanqieCloudProgress(
          localTimeMs: 500,
          cloudTimeMs: 200,
          localHasPosition: true,
        ),
        isFalse,
      );
      // 没有章节位置的空历史不能阻止首次云同步。
      expect(
        shouldApplyFanqieCloudProgress(
          localTimeMs: 500,
          cloudTimeMs: 200,
          localHasPosition: false,
        ),
        isTrue,
      );
    });

    test(
      'report uses App progress_rate and never sends local scroll offsets',
      () {
        final report = fanqieProgressReport(
          bookId: '100',
          itemId: '200',
          localProgress: 0.3328,
          nowMs: 1796544351000,
        );

        expect(report['book_id'], '100');
        expect(report['item_id'], '200');
        expect(report['progress_rate'], '0.3328');
        expect(report['read_timestamp_ms'], 1796544351000);
        expect(report['book_type'], 0);
        expect(report['genre_type'], '0');
        expect(report.containsKey('position'), isFalse);
        expect(report.containsKey('paragraph_id'), isFalse);
        expect(report.containsKey('read_progress'), isFalse);
      },
    );
  });
}
