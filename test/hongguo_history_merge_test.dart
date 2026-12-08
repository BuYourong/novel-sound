import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/hongguo_cloud_favorite.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/services/library_store.dart';
import 'package:fqapp/services/shelf_store.dart';
import 'package:hive_ce_flutter/hive_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late LibraryStore store;
  late ShelfStore shelf;
  late Box<dynamic> historyBox;
  late Directory directory;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('fq-hongguo-merge-');
    SharedPreferences.setMockInitialValues({});
    Hive.init(directory.path);
    store = LibraryStore.instance;
    await store.init();
    shelf = ShelfStore.instance;
    await shelf.init();
    historyBox = Hive.box('history');
  });

  tearDown(() async {
    await Hive.close();
    await directory.delete(recursive: true);
  });

  test(
    'newer cloud video record is inserted without touching novels',
    () async {
      await store.addHistory({
        'id': '100',
        'kind': 'book',
        'title': '小说',
        'chapterId': '101',
        'time': 100,
        'progress': 0.2,
      });

      final changed = await store.mergeHongguoCloudProgress([
        _cloudRecord(time: 200, title: '短剧'),
      ]);

      expect(changed, 1);
      final video = await store.historyEntry('7500000000000000001');
      expect(video, isNotNull);
      expect(video!['kind'], 'video');
      expect(video['episodeId'], '7500000000000000002');
      expect(video['position'], 12.5);
      expect(video['time'], 200);
      expect((await store.historyEntry('100'))!['chapterId'], '101');
    },
  );

  test('stale or equal cloud timestamps preserve local playback', () async {
    final local = _localVideo(time: 300);
    await store.addHistory(local);

    final changed = await store.mergeHongguoCloudProgress([
      _cloudRecord(time: 300, title: '云端标题'),
      _cloudRecord(time: 200, title: '旧标题'),
    ]);

    expect(changed, 0);
    final current = await store.historyEntry('7500000000000000001');
    expect(current!['episodeId'], 'local-episode');
    expect(current['position'], 88);
    expect(current['title'], '本机剧名');
    expect(current['time'], 300);
  });

  test(
    'metadata-only classification never rewrites playback progress',
    () async {
      await store.addHistory(_localVideo(time: 300));

      final changed = await store.mergeHongguoCloudProgress([
        {
          ..._cloudRecord(time: 100),
          'videoType': VideoTypes.motionComic,
          'categories': ['动态漫'],
          'metadataOnly': true,
        },
      ]);

      expect(changed, 1);
      final current = await store.historyEntry('7500000000000000001');
      expect(current!['videoType'], VideoTypes.motionComic);
      expect(current['categories'], ['动态漫']);
      expect(current['episodeId'], 'local-episode');
      expect(current['position'], 88);
      expect(current['time'], 300);
      expect(current.containsKey('metadataOnly'), isFalse);
    },
  );

  test('newer cloud position preserves existing title and cover', () async {
    await store.addHistory(_localVideo(time: 100));

    await store.mergeHongguoCloudProgress([
      _cloudRecord(time: 200, title: '', cover: ''),
    ]);

    final current = await store.historyEntry('7500000000000000001');
    expect(current!['title'], '本机剧名');
    expect(current['cover'], 'local-cover');
    expect(current['episodeId'], '7500000000000000002');
    expect(current['time'], 200);
  });

  test(
    'favorites merge into shelf without deleting local-only entries',
    () async {
      await store.addHistory(_localVideo(time: 100));
      await shelf.add(
        HongguoCloudFavorite(
          seriesId: '7500000000000000009',
          title: '本机独有收藏',
          cover: 'local-only',
          addedAtMs: 100,
        ).toMediaItem(),
      );

      final result = await store.mergeHongguoCloudFavorites([
        HongguoCloudFavorite(
          seriesId: '7500000000000000001',
          title: '',
          cover: '',
          addedAtMs: 1765000000000,
        ),
        HongguoCloudFavorite(
          seriesId: '7500000000000000003',
          title: '第二个收藏',
          cover: 'cover-3',
          addedAtMs: 1765000000123,
        ),
      ], nowMs: 1765000001000);

      expect(result.addedOrUpdated, 2);
      expect(result.skipped, 0);
      final first = shelf.records().firstWhere(
        (record) => record.item.seriesId == '7500000000000000001',
      );
      expect(first.item.title, '本机剧名');
      expect(first.item.cover, 'local-cover');
      expect(first.addedAt.millisecondsSinceEpoch, 1765000000000);
      expect(shelf.contains('video', '7500000000000000009'), isTrue);
      expect(shelf.contains('book', '100'), isFalse);
    },
  );

  test('motion comic favorite migrates legacy video shelf key', () async {
    final legacy = HongguoCloudFavorite(
      seriesId: '7500000000000000001',
      title: '本机漫剧',
      cover: 'local-cover',
      addedAtMs: 100,
    ).toMediaItem();
    await shelf.importCloudFavorite(
      legacy,
      addedAt: DateTime.fromMillisecondsSinceEpoch(100),
    );

    await store.mergeHongguoCloudFavorites([
      HongguoCloudFavorite(
        seriesId: '7500000000000000001',
        title: '云端漫剧',
        cover: 'cloud-cover',
        addedAtMs: 200,
        videoType: VideoTypes.motionComic,
        typeResolved: true,
        categories: const ['动态漫'],
      ),
    ]);

    expect(shelf.contains('video', '7500000000000000001'), isFalse);
    expect(shelf.contains('manju', '7500000000000000001'), isTrue);
    final record = shelf.records().single;
    expect(record.item.kind, 'manju');
    expect(record.item.categories, contains('动态漫'));
    expect(record.addedAt.millisecondsSinceEpoch, 100);
  });

  test(
    'existing manju kind survives a cloud row without type evidence',
    () async {
      await shelf.add(
        HongguoCloudFavorite(
          seriesId: '7500000000000000001',
          title: '本机漫剧',
          cover: 'local-cover',
          addedAtMs: 100,
          kind: 'manju',
        ).toMediaItem(),
      );

      await store.mergeHongguoCloudFavorites([
        HongguoCloudFavorite(
          seriesId: '7500000000000000001',
          title: '云端标题',
          cover: '',
          addedAtMs: 200,
        ),
      ]);

      expect(shelf.contains('manju', '7500000000000000001'), isTrue);
      expect(shelf.contains('video', '7500000000000000001'), isFalse);
      expect(shelf.records().single.item.kind, 'manju');
    },
  );

  test(
    'favorite without any title is skipped instead of creating empty card',
    () async {
      final result = await store.mergeHongguoCloudFavorites([
        HongguoCloudFavorite(
          seriesId: '7500000000000000004',
          title: '',
          cover: '',
          addedAtMs: 0,
        ),
      ], nowMs: 1765000001000);

      expect(result.addedOrUpdated, 0);
      expect(result.skipped, 1);
      expect(shelf.records(), isEmpty);
    },
  );

  test('invalid cloud record never creates a partial history entry', () async {
    final changed = await store.mergeHongguoCloudProgress([
      {..._cloudRecord(time: 200), 'episodeId': ''},
    ]);

    expect(changed, 0);
    expect(historyBox.isEmpty, isTrue);
  });
}

Map<String, dynamic> _localVideo({required int time}) => {
  'id': '7500000000000000001',
  'kind': 'video',
  'source': 'fanqie',
  'title': '本机剧名',
  'cover': 'local-cover',
  'episodeId': 'local-episode',
  'chapterId': 'local-episode',
  'episode': 3,
  'position': 88.0,
  'duration': 100.0,
  'progress': 0.88,
  'time': time,
};

Map<String, dynamic> _cloudRecord({
  required int time,
  String title = '云端短剧',
  String cover = 'cloud-cover',
}) => {
  'id': '7500000000000000001',
  'bookId': '7500000000000000001',
  'seriesId': '7500000000000000001',
  'kind': 'video',
  'source': 'fanqie',
  'title': title,
  'cover': cover,
  'episodeId': '7500000000000000002',
  'chapterId': '7500000000000000002',
  'episode': 11,
  'position': 12.5,
  'duration': 90.0,
  'maxScroll': 90.0,
  'progress': 12.5 / 90,
  'time': time,
  'hongguoCloudImported': true,
};
